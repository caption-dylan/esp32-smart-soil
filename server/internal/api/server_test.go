package api

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
	db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

type testAPI struct{t *testing.T; s *Server; url string}
func fixture(t *testing.T)*testAPI{return fixtureAt(t,"https://example.test","")}
func fixtureAt(t *testing.T,publicURL,basePath string)*testAPI{
	store,e:=db.Open(filepath.Join(t.TempDir(),"test.sqlite3"));if e!=nil{t.Fatal(e)}
	s,e:=New(store,"",publicURL);if e!=nil{t.Fatal(e)}
	var handler http.Handler=s
	if basePath!=""{handler=http.StripPrefix(basePath,s)}
	h:=httptest.NewServer(handler)
	t.Cleanup(func(){s.Close();h.Close();store.DB.Close()})
	return &testAPI{t,s,h.URL+basePath}
}
func(a *testAPI)call(method,path,token string,body any,status int)map[string]any{
	a.t.Helper()
	var r io.Reader
	if body!=nil{b,e:=json.Marshal(body);if e!=nil{a.t.Fatal(e)};r=bytes.NewReader(b)}
	req,e:=http.NewRequest(method,a.url+path,r);if e!=nil{a.t.Fatal(e)}
	req.Header.Set("Content-Type","application/json");if token!=""{req.Header.Set("Authorization","Bearer "+token)}
	ctx,cancel:=context.WithTimeout(context.Background(),5*time.Second);defer cancel()
	res,e:=http.DefaultClient.Do(req.WithContext(ctx));if e!=nil{a.t.Fatal(e)};defer res.Body.Close()
	var envelope struct{Code string;Data map[string]any};if e=json.NewDecoder(res.Body).Decode(&envelope);e!=nil{a.t.Fatal(e)}
	if res.StatusCode!=status{a.t.Fatalf("%s %s: got %d (%s), want %d",method,path,res.StatusCode,envelope.Code,status)}
	if status<300&&envelope.Code!="OK"{a.t.Fatalf("unexpected code %s",envelope.Code)}
	return envelope.Data
}
func keys(t *testing.T)(string,ed25519.PrivateKey){t.Helper();pub,priv,e:=ed25519.GenerateKey(rand.Reader);if e!=nil{t.Fatal(e)};return base64.RawURLEncoding.EncodeToString(pub),priv}
func sign(p ed25519.PrivateKey,msg string)string{return base64.RawURLEncoding.EncodeToString(ed25519.Sign(p,[]byte(msg)))}
func str(v map[string]any,k string)string{return v[k].(string)}
func(a *testAPI)login(id string)map[string]any{
	p,k:=keys(a.t)
	v:=a.call("POST",prefix+"/auth/installations","",map[string]any{"installationId":id,"publicKey":p},201)
	cid:=str(v,"challengeId");sig:=sign(k,"smart-home/install/v1\n"+id+"\n"+cid+"\n"+str(v,"challenge"))
	b:=map[string]any{"installationId":id,"challengeId":cid,"signature":sig}
	session:=a.call("POST",prefix+"/auth/token","",b,200)
	a.call("POST",prefix+"/auth/token","",b,401)
	return session
}
func(a *testAPI)socket(path,token,device string)*websocket.Conn{
	a.t.Helper()
	h:=http.Header{"Authorization":[]string{"Bearer "+token}}
	if device!=""{h.Set("X-Device-ID",device)}
	ctx,cancel:=context.WithTimeout(context.Background(),5*time.Second);defer cancel()
	c,_,e:=websocket.Dial(ctx,strings.Replace(a.url,"http","ws",1)+path,&websocket.DialOptions{HTTPHeader:h});if e!=nil{a.t.Fatal(e)}
	a.t.Cleanup(func(){c.CloseNow()});return c
}
func write(t *testing.T,c *websocket.Conn,m model.Message){t.Helper();ctx,cancel:=context.WithTimeout(context.Background(),5*time.Second);defer cancel();if e:=wsjson.Write(ctx,c,m);e!=nil{t.Fatal(e)}}
func readType(t *testing.T,c *websocket.Conn,typ string)model.Message{
	t.Helper();ctx,cancel:=context.WithTimeout(context.Background(),5*time.Second);defer cancel()
	for{var m model.Message;if e:=wsjson.Read(ctx,c,&m);e!=nil{t.Fatal(e)};if m.Type==typ{return m};if m.Type=="ERROR"{t.Fatalf("device error %s",m.Payload)}}
}
func TestAuthAndHomes(t *testing.T){
	a:=fixture(t);a.call("GET","/healthz","",nil,200)
	a.call("GET",prefix+"/homes","",nil,401)
	s:=a.login("owner");token:=str(s,"accessToken")
	other:=str(a.login("other"),"accessToken")
	h:=a.call("POST",prefix+"/homes",token,map[string]string{"name":"My home"},201);id:=str(h,"id")
	a.call("GET",prefix+"/homes",token,nil,200)
	a.call("PATCH",prefix+"/homes/"+id,other,map[string]string{"name":"Stolen"},403)
	a.call("PATCH",prefix+"/homes/"+id,token,map[string]string{"name":"Home"},200)
	room:=a.call("POST",prefix+"/homes/"+id+"/rooms",token,map[string]any{"name":"Balcony","sortOrder":0},201)
	rid:=str(room,"id");a.call("GET",prefix+"/homes/"+id+"/rooms",token,nil,200)
	a.call("PATCH",prefix+"/rooms/"+rid,token,map[string]any{"name":"Garden","sortOrder":1},200)
	a.call("DELETE",prefix+"/homes/"+id,token,nil,409)
	a.call("DELETE",prefix+"/rooms/"+rid,token,nil,200)
	a.call("DELETE",prefix+"/homes/"+id,token,nil,200)
	re:=a.call("POST",prefix+"/auth/refresh","",map[string]string{"refreshToken":str(s,"refreshToken")},200)
	a.call("GET",prefix+"/homes",token,nil,401)
	a.call("POST",prefix+"/auth/refresh","",map[string]string{"refreshToken":str(s,"refreshToken")},401)
	a.call("POST",prefix+"/auth/revoke","",map[string]string{"refreshToken":str(re,"refreshToken")},200)
	a.call("GET",prefix+"/homes",str(re,"accessToken"),nil,401)
}
func TestProvisionAndDeviceLifecycle(t *testing.T){
	a:=fixtureAt(t,"https://example.test/soil/","/soil");token:=str(a.login("owner"),"accessToken");other:=str(a.login("other"),"accessToken")
	h:=str(a.call("POST",prefix+"/homes",token,map[string]string{"name":"Home"},201),"id")
	rid:=str(a.call("POST",prefix+"/homes/"+h+"/rooms",token,map[string]string{"name":"Balcony"},201),"id")
	pk,priv:=keys(t);ownership:=secret()
	a.s.mu.Lock();a.s.enrollment["soil-01"]=model.Enrollment{HardwareID:"soil-01",PublicKey:pk,OwnershipHash:digest(ownership)};a.s.mu.Unlock()
	prov:=prefix+"/provisioning/sessions"
	a.call("POST",prov,token,map[string]any{"homeId":h,"hardwareId":"soil-01","ownershipProof":"bad"},403)
	body:=map[string]any{"homeId":h,"roomId":rid,"hardwareId":"soil-01","ownershipProof":ownership}
	p:=a.call("POST",prov,token,body,201);sid:=str(p,"sessionId");a.call("GET",prov+"/"+sid,token,nil,200)
	a.call("GET",prov+"/"+sid,other,nil,403)
	if items:=a.call("GET",prov,token,nil,200)["items"].([]any);len(items)!=1||items[0].(map[string]any)["id"]!=sid||items[0].(map[string]any)["ClaimDigest"]!=nil{t.Fatal("unexpected pending sessions",items)}
	if items:=a.call("GET",prov,other,nil,200)["items"].([]any);len(items)!=0{t.Fatal("other owner sessions exposed")}
	a.call("DELETE",prov+"/"+sid,token,nil,200)
	a.call("DELETE",prov+"/"+sid,token,nil,200)
	if items:=a.call("GET",prov,token,nil,200)["items"].([]any);len(items)!=0{t.Fatal("cancelled session listed")}
	p=a.call("POST",prov,token,body,201);sid=str(p,"sessionId")
	p=a.call("POST",prov+"/"+sid+"/retry",token,nil,200);claim:=str(p,"claimToken")
	reg:=map[string]any{"hardwareId":"soil-01","model":"Smart Soil","type":"SMART_IRRIGATION","firmwareVersion":"1.0.0","protocolVersion":1,"sessionId":sid,"claimToken":claim,"devicePublicKey":pk,"registrationProof":"bad","capabilities":[]model.Capability{{Key:"pump",Type:"Boolean",Writable:true},{Key:"autoMode",Type:"Boolean",Writable:true},{Key:"moistureThreshold",Type:"Percentage",Writable:true}}}
	a.call("POST",prefix+"/devices/register","",reg,403)
	reg["registrationProof"]=sign(priv,"smart-home/device/v1\nsoil-01\n"+sid+"\n"+claim)
	d:=a.call("POST",prefix+"/devices/register","",reg,201);id:=str(d,"deviceId");base:=prefix+"/devices/"+id
	if str(d,"wsUrl")!="wss://example.test/soil/api/v1/ws/device"{t.Fatal("incorrect device websocket URL",d["wsUrl"])}
	a.call("POST",prefix+"/devices/register","",reg,410)
	a.call("GET",prefix+"/devices",token,nil,200)
	a.call("GET",base,token,nil,200);a.call("GET",base,other,nil,403)
	a.call("PATCH",base,token,map[string]any{"name":"Garden soil","roomId":nil},200)
	a.call("GET",base+"/capabilities",token,nil,200)
	a.call("GET",base+"/state",token,nil,200)
    a.call("GET",base+"/config",token,nil,200)
    // Legacy firmware must not silently accept a schedule that it cannot
    // enforce, even if a valid user submits a versioned config update.
    a.call("PATCH",base+"/config",token,map[string]any{
        "expectedVersion":1,"commandId":"legacy-schedule",
        "changes":map[string]any{"wateringSchedule":model.DefaultWateringSchedule()},
    },422)
	// Binding must complete after authenticated registration even when the
	// device has not opened its realtime socket yet. Connectivity is tracked
	// independently and remains offline until HELLO arrives.
	completed:=a.call("POST",prov+"/"+sid+"/complete",token,map[string]string{"deviceId":id},200)
	if completed["bindingStatus"]!="COMPLETED"{t.Fatal("binding did not complete while device was offline",completed)}
	stateBeforeSocket:=a.call("GET",base+"/state",token,nil,200)
	if stateBeforeSocket["online"]!=false{t.Fatal("newly registered device should remain offline until its socket HELLO",stateBeforeSocket)}
	// Completion is idempotent; retrying it must not require the device to be online.
	a.call("POST",prov+"/"+sid+"/complete",token,map[string]string{"deviceId":id},200)
	command:=map[string]any{"commandId":"cmd-1","action":"SET_PUMP","params":map[string]any{"enabled":true,"durationSeconds":10}}
	a.call("POST",base+"/commands",token,command,503)
	client:=a.socket(prefix+"/ws/client",token,"")
	c:=a.socket(prefix+"/ws/device",str(d,"deviceToken"),id)
	state:=model.DeviceState{DeviceID:id,BootID:"boot-1",Sequence:1,ConfigVersion:1,Properties:json.RawMessage("{\"soilMoisture\":46,\"pumpEnabled\":false}")}
	write(t,c,message("HELLO",id,map[string]any{"firmwareVersion":"2.2.0-watering-hours","state":state}))
	readType(t,c,"HEARTBEAT_ACK");readType(t,client,"DEVICE_ONLINE")
	a.call("POST",prov+"/"+sid+"/complete",token,map[string]string{"deviceId":id},200)
	if items:=a.call("GET",prov,token,nil,200)["items"].([]any);len(items)!=0{t.Fatal("completed session listed")}
	a.call("DELETE",prov+"/"+sid,token,nil,409)
	// Move a completed binding within the same installation without replacing its device ID or credentials.
	target:=str(a.call("POST",prefix+"/homes",token,map[string]string{"name":"Second home"},201),"id")
	targetRoom:=str(a.call("POST",prefix+"/homes/"+target+"/rooms",token,map[string]string{"name":"Garden"},201),"id")
	foreign:=str(a.call("POST",prefix+"/homes",other,map[string]string{"name":"Other home"},201),"id")
	a.call("PATCH",base,token,map[string]any{"homeId":foreign},403)
	a.call("PATCH",base,token,map[string]any{"homeId":target,"roomId":rid},400)
	moved:=a.call("PATCH",base,token,map[string]any{"homeId":target,"roomId":targetRoom},200)
	if moved["id"]!=id||moved["homeId"]!=target||moved["roomId"]!=targetRoom{t.Fatal(moved)}
	if items:=a.call("GET",prefix+"/devices?homeId="+h,token,nil,200)["items"].([]any);len(items)!=0{t.Fatal("device remains in source home")}
	if items:=a.call("GET",prefix+"/devices?homeId="+target,token,nil,200)["items"].([]any);len(items)!=1{t.Fatal("device missing in target home")}
	moved=a.call("PATCH",base,token,map[string]any{"homeId":h},200)
	if moved["homeId"]!=h||moved["roomId"]!=nil{t.Fatal("old room not cleared",moved)}
	a.call("GET",base+"/history",token,nil,200)
	unsafe:=map[string]any{"commandId":"unsafe","action":"SET_PUMP","params":map[string]any{"enabled":true,"durationSeconds":99}}
	a.call("POST",base+"/commands",token,unsafe,422)
	a.call("POST",base+"/commands",token,command,202)
	m:=readType(t,c,"COMMAND");var sent model.Command;if json.Unmarshal(m.Payload,&sent)!=nil||sent.ID!="cmd-1"{t.Fatal("unexpected command")}
	a.call("POST",base+"/commands",token,command,202)
	write(t,c,message("COMMAND_ACK",id,map[string]string{"commandId":"cmd-1","status":"ACKNOWLEDGED"}))
	write(t,c,message("COMMAND_RESULT",id,map[string]string{"commandId":"cmd-1","status":"SUCCESS"}))
	// The heartbeat acknowledgement is sent only after the preceding messages are processed.
	write(t,c,message("HEARTBEAT",id,map[string]any{}));readType(t,c,"HEARTBEAT_ACK")
	v:=a.call("GET",prefix+"/commands/cmd-1",token,nil,200);if v["status"]!="SUCCESS"{t.Fatal(v)}
	a.call("GET",base+"/commands",token,nil,200)
    schedule:=model.DefaultWateringSchedule()
    invalid:=schedule;invalid.MorningEndMinute=invalid.MorningStartMinute
    a.call("PATCH",base+"/config",token,map[string]any{
        "expectedVersion":1,"commandId":"bad-schedule",
        "changes":map[string]any{"wateringSchedule":invalid},
    },400)
    config:=map[string]any{"expectedVersion":1,"commandId":"cfg-1","changes":map[string]any{
        "dryRaw":712,"wetRaw":294,"autoMode":true,"wateringSchedule":schedule,
    }}
	a.call("PATCH",base+"/config",token,config,202);readType(t,c,"COMMAND")
	a.call("PATCH",base+"/config",token,config,202)
	a.call("PATCH",base+"/config",token,map[string]any{"expectedVersion":1,"commandId":"cfg-2","changes":map[string]any{"autoMode":false}},409)
	state.Sequence=2;state.ConfigVersion=2;write(t,c,message("STATE_REPORT",id,state))
	write(t,c,message("HEARTBEAT",id,map[string]any{}));readType(t,c,"HEARTBEAT_ACK")
	v=a.call("GET",base+"/state",token,nil,200);if v["configVersion"]!=float64(2){t.Fatal(v)}
	a.call("DELETE",base,token,nil,200);a.call("GET",base,token,nil,404)
}
func TestPersistentRecords(t *testing.T){
	path:=filepath.Join(t.TempDir(),"test.sqlite3")
	s,e:=db.Open(path);if e!=nil{t.Fatal(e)}
	h:=model.Home{ID:"home",OwnerID:"owner",Name:"Home"}
	if e=db.Put(s.DB,"homes",h.ID,h.OwnerID,h);e!=nil{t.Fatal(e)}
	s.DB.Close();s,e=db.Open(path);if e!=nil{t.Fatal(e)};defer s.DB.Close()
	got,e:=db.Get[model.Home](s.DB,"homes","home");if e!=nil||got.Name!="Home"{t.Fatalf("persist: %v %v",got,e)}
}
