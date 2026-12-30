package api

import (
	"encoding/json"
    "crypto/x509"
    "encoding/pem"
	"reflect"
    "strconv"
	"strings"
	"time"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
	db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

type commandInput struct{CommandID,Action string;Params json.RawMessage;ExpiresAt *time.Time}
func terminal(status string)bool{return status=="SUCCESS"||status=="FAILED"||status=="TIMEOUT"}
func hasCapability(d model.Device,key string)bool{for _,c:=range d.Capabilities{if c.Key==key&&c.Writable{return true}};return false}
func requireCapability(d model.Device,key string){if !hasCapability(d,key){fail(422,"UNSUPPORTED_COMMAND","Unsupported device capability")}}
func parseParams(b json.RawMessage,v any){
	if len(b)==0{b=json.RawMessage("{}")}
	dec:=json.NewDecoder(strings.NewReader(string(b)));dec.DisallowUnknownFields()
	if string(b)=="null"||dec.Decode(v)!=nil{invalid("Invalid command parameters")}
}
func firmwareHasPowerMode(version string) bool {
    v:=strings.SplitN(version,".",3)
    if len(v)<2 {return false}
    major,e1:=strconv.Atoi(v[0]);minor,e2:=strconv.Atoi(v[1])
    return e1==nil&&e2==nil&&(major>2 || (major==2&&minor>=6))
}
func firmwareHasWateringHours(version string) bool {
    v:=strings.SplitN(version,".",3)
    if len(v)<2 {return false}
    major,e1:=strconv.Atoi(v[0]);minor,e2:=strconv.Atoi(v[1])
    return e1==nil&&e2==nil&&(major>2 || (major==2&&minor>=2))
}
func validateConfig(v model.DeviceConfig){
    if v.PowerMode=="" { v.PowerMode="smart" }
    if v.PowerMode!="normal" && v.PowerMode!="smart" && v.PowerMode!="super" {invalid("Invalid power mode")}
	if v.WateringSchedule!=nil && !v.WateringSchedule.Valid(){invalid("Invalid watering schedule") }
	if v.MoistureThreshold<0||v.MoistureThreshold>=100||v.MoistureHysteresis<1||v.MoistureThreshold+v.MoistureHysteresis>100||v.MaxPumpDurationSeconds<1||v.MaxPumpDurationSeconds>30||v.PumpCooldownSeconds<30||v.PumpCooldownSeconds>86400||v.ReportIntervalSeconds<2||v.ReportIntervalSeconds>300{invalid("Configuration outside safety bounds")}
	if (v.DryRaw==nil)!=(v.WetRaw==nil){invalid("Both calibration values required")}
	if v.DryRaw!=nil&&(*v.DryRaw>1023||*v.WetRaw<0||*v.DryRaw-*v.WetRaw<20){invalid("Invalid calibration range")}
}
func validateCommand(d model.Device,c model.DeviceConfig,in commandInput){
	if !d.IsSoil(){
		switch in.Action{
		case "SET_PROPERTY":
			var v struct{Key string;Value json.RawMessage};parseParams(in.Params,&v)
			for _,cap:=range d.Capabilities{if cap.Key==v.Key&&d.CanSetProperty(cap,v.Value){return}}
			fail(422,"UNSUPPORTED_COMMAND","Unsupported property or value")
		case "REQUEST_STATE","REBOOT":var v struct{};parseParams(in.Params,&v);return
		default:fail(422,"UNSUPPORTED_COMMAND","Action not supported by device profile")
		}
	}
	switch in.Action{
	case "SET_PUMP":
		requireCapability(d,"pump");var v struct{Enabled *bool;DurationSeconds *int64;Interactive *bool};parseParams(in.Params,&v)
		if v.Enabled==nil{invalid("enabled is required")}
		if *v.Enabled&&(v.DurationSeconds==nil||*v.DurationSeconds<1||*v.DurationSeconds>c.MaxPumpDurationSeconds){fail(422,"SAFETY_LIMIT_REACHED","Pump duration exceeds configured limit")}
	case "SET_AUTO_MODE":
		requireCapability(d,"autoMode");var v struct{Enabled *bool};parseParams(in.Params,&v);if v.Enabled==nil{invalid("enabled required")};c.AutoMode=*v.Enabled;validateConfig(c)
	case "SET_MOISTURE_THRESHOLD":
		requireCapability(d,"moistureThreshold");var v struct{Threshold *float64};parseParams(in.Params,&v);if v.Threshold==nil{invalid("threshold required")};c.MoistureThreshold=*v.Threshold;validateConfig(c)
	case "SET_REPORT_INTERVAL":
		var v struct{Seconds *int64};parseParams(in.Params,&v);if v.Seconds==nil{invalid("seconds required")};c.ReportIntervalSeconds=*v.Seconds;validateConfig(c)
	case "CALIBRATE_SENSOR":
		var v struct{DryRaw,WetRaw *int64};parseParams(in.Params,&v);if v.DryRaw==nil||v.WetRaw==nil{invalid("Calibration values required")};c.DryRaw=v.DryRaw;c.WetRaw=v.WetRaw;validateConfig(c)
	case "REQUEST_STATE","REBOOT":
		var v struct{};parseParams(in.Params,&v)
    case "OTA_INSTALL":
        if !d.IsSoil() { fail(422,"UNSUPPORTED_COMMAND","OTA is only supported by Smart Soil firmware") }
        var v struct{};parseParams(in.Params,&v)
	case "TRUST_UPDATE":
        var v struct {
            Version uint32 `json:"version"`
            CAPEM string `json:"caPem"`
        }
        parseParams(in.Params,&v)
        if v.Version<2||v.Version>1000000 {invalid("Invalid trust version")}
        validateTrustBundle(v.CAPEM)
	case "FACTORY_RESET":
		fail(422,"UNSUPPORTED_COMMAND","Factory reset requires physical authorization; not enabled in this stage")
	default:fail(422,"UNSUPPORTED_COMMAND","Unsupported action")
	}
}
// Only bounded, unexpired, self-signed CA roots may be submitted.
// The firmware independently checks the proposed roots against the current
// authenticated TLS peer before committing the new NVS trust configuration.
func validateTrustBundle(data string) {
    if len(data)<100||len(data)>=3072 { invalid("CA bundle size invalid") }
    remaining:=[]byte(strings.TrimSpace(data))
    count:=0
    for len(remaining)>0 {
        block,rest:=pem.Decode(remaining)
        if block==nil||block.Type!="CERTIFICATE"||len(block.Headers)!=0 {
            invalid("CA bundle must contain PEM certificates only")
        }
        cert,err:=x509.ParseCertificate(block.Bytes)
        if err!=nil||!cert.IsCA||cert.KeyUsage&x509.KeyUsageCertSign==0||
           cert.CheckSignatureFrom(cert)!=nil||
           now().Before(cert.NotBefore)||!now().Before(cert.NotAfter) {
            invalid("CA bundle requires currently valid, self-signed CA roots")
        }
        count++
        if count>3 {invalid("Too many CA roots")}
        remaining=[]byte(strings.TrimSpace(string(rest)))
    }
    if count==0 {invalid("CA bundle empty")}
}
func(s *Server)existing(q *request,d model.Device,in commandInput)(model.Command,bool){
	if !validID(in.CommandID){invalid("A unique commandId is required")}
	v,e:=db.Get[model.Command](q.q,"device_commands",in.CommandID)
	if db.Missing(e){return v,false};check(e)
	if v.DeviceID!=d.ID||v.IssuedBy!=q.owner||v.Action!=in.Action{conflict("Command ID already used")}
	var a,b any;_ = json.Unmarshal(v.Params,&a);_ = json.Unmarshal(in.Params,&b)
	if !reflect.DeepEqual(a,b){conflict("Command ID already used with different parameters")}
	return v,true
}
func(s *Server)enqueue(q *request,d model.Device,in commandInput)model.Command{
	if len(in.Params)==0{in.Params=json.RawMessage("{}")}
	if v,exists:=s.existing(q,d,in);exists{return v}
	if !s.online(d.ID){fail(503,"DEVICE_OFFLINE","Device is offline")}
	p:=s.devices[d.ID];if len(p.out)>=cap(p.out){fail(429,"RATE_LIMITED","Device command queue is full")}
	t:=now();expiry:=t.Add(10*time.Second);if in.Action=="OTA_INSTALL"{expiry=t.Add(20*time.Minute)}
	if in.ExpiresAt!=nil{expiry=*in.ExpiresAt;if !expiry.After(t)||expiry.After(t.Add(60*time.Second)){invalid("Invalid command expiry")}}
	v:=model.Command{ID:in.CommandID,DeviceID:d.ID,Action:in.Action,Params:in.Params,Source:"REMOTE",Status:"SENT",IssuedBy:q.owner,CreatedAt:t,ExpiresAt:expiry}
	save(q.q,"device_commands",v.ID,d.ID,v)
	q.after=append(q.after,func(){s.send(p,message("COMMAND",d.ID,v));s.broadcast(d.ID,"COMMAND_CHANGED",v)})
	return v
}
func(s *Server)commandRoutes(){
	s.route("POST "+prefix+"/devices/{id}/commands",true,func(q *request)result{
		d:=q.device(q.id());var in commandInput;decode(q.r,&in);if len(in.Params)==0{in.Params=json.RawMessage("{}")}
		if v,exists:=s.existing(q,d,in);exists{return accepted(v)}
		var c model.DeviceConfig;if d.IsSoil(){c=get[model.DeviceConfig](q.q,"device_configs",d.ID)};validateCommand(d,c,in)
        if in.Action=="OTA_INSTALL" {
            state:=get[model.DeviceState](q.q,"device_states",d.ID)
            var properties map[string]json.RawMessage
            var available bool
            if json.Unmarshal(state.Properties,&properties)!=nil || json.Unmarshal(properties["otaAvailable"],&available)!=nil || !available {
                fail(409,"OTA_NOT_AVAILABLE","No verified firmware update is currently available")
            }
        }
		// Device configuration is authoritative only after CONFIG_REPORT/STATE_REPORT.
		// Configuration actions use the versioned configuration endpoint to prevent drift.
		switch in.Action{
		case "SET_AUTO_MODE","SET_MOISTURE_THRESHOLD","SET_REPORT_INTERVAL","CALIBRATE_SENSOR":
			fail(422,"UNSUPPORTED_COMMAND","Use PATCH /devices/{id}/config for versioned configuration changes")
		}
		return accepted(s.enqueue(q,d,in))
	})
	s.route("PATCH "+prefix+"/devices/{id}/config",true,func(q *request)result{
		d:=q.device(q.id());if !d.IsSoil(){fail(422,"UNSUPPORTED_COMMAND","Device has no soil configuration")};var in struct{ExpectedVersion int64;Changes map[string]json.RawMessage;CommandID string};decode(q.r,&in)
		if len(in.Changes)==0{invalid("No configuration changes")}
		old,e:=db.Get[model.Command](q.q,"device_commands",in.CommandID)
		if e==nil{
			if old.DeviceID!=d.ID||old.IssuedBy!=q.owner||old.Action!="CONFIG_SYNC"{conflict("Command ID already used")}
			var prior struct{ExpectedVersion int64;Changes map[string]json.RawMessage;Config model.DeviceConfig};check(json.Unmarshal(old.Params,&prior))
			var a,b any;_ = json.Unmarshal(raw(prior.Changes),&a);_ = json.Unmarshal(raw(in.Changes),&b)
			if prior.ExpectedVersion!=in.ExpectedVersion||!reflect.DeepEqual(a,b){conflict("Command ID already used with different parameters")}
			return accepted(map[string]any{"desiredConfigVersion":prior.Config.Version,"command":old})
		};if !db.Missing(e){check(e)}
		c:=get[model.DeviceConfig](q.q,"device_configs",d.ID);if c.Version!=in.ExpectedVersion{conflict("Configuration version changed")}
		var m map[string]json.RawMessage;check(json.Unmarshal(raw(c),&m))
		for k,v:=range in.Changes{switch k{
		case "autoMode":requireCapability(d,"autoMode")
		case "moistureThreshold","moistureHysteresis":requireCapability(d,"moistureThreshold")
		case "maxPumpDurationSeconds","pumpCooldownSeconds":requireCapability(d,"pump")
		case "reportIntervalSeconds","dryRaw","wetRaw":
        case "wateringSchedule":requireCapability(d,"autoMode")
        case "powerMode":
            if !firmwareHasPowerMode(d.FirmwareVersion) {fail(422,"FIRMWARE_INCOMPATIBLE","Upgrade device firmware to 2.6.0 or later to change power mode")}
            var mode string
            if json.Unmarshal(v,&mode)!=nil || (mode!="normal"&&mode!="smart"&&mode!="super") {invalid("Invalid power mode")}
		default:invalid("Unsupported configuration field")
		};if string(v)=="null"&&k!="dryRaw"&&k!="wetRaw"{invalid("Null configuration value")};m[k]=v}
		if e:=json.Unmarshal(raw(m),&c);e!=nil{invalid("Invalid configuration value")};
        if c.WateringSchedule==nil { s:=model.DefaultWateringSchedule();c.WateringSchedule=&s }
        if c.PowerMode=="" { c.PowerMode="smart" }
        if _,changed:=in.Changes["powerMode"];changed && !firmwareHasPowerMode(d.FirmwareVersion) {
            fail(422,"FIRMWARE_INCOMPATIBLE","Upgrade device firmware to 2.6.0 or later to change power mode")
        }
        validateConfig(c)
        if !firmwareHasWateringHours(d.FirmwareVersion) {
            if _,found:=in.Changes["wateringSchedule"];found {
                fail(422,"FIRMWARE_INCOMPATIBLE","Device firmware must support local watering hours")
            }
            if c.AutoMode {
                fail(422,"FIRMWARE_INCOMPATIBLE","Upgrade firmware before enabling automatic watering")
            }
        }
        c.Version++;c.UpdatedAt=now()
		params:=raw(map[string]any{"config":c,"expectedVersion":in.ExpectedVersion,"changes":in.Changes})
		cmd:=s.enqueue(q,d,commandInput{CommandID:in.CommandID,Action:"CONFIG_SYNC",Params:params})
		save(q.q,"device_configs",d.ID,d.ID,c);return accepted(map[string]any{"desiredConfigVersion":c.Version,"command":cmd})
	})
}
