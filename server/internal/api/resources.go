package api

import (
	"crypto/subtle"
	"encoding/json"
	"net/http"
	"log/slog"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
	db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

const prefix="/api/v1"
func(s *Server)issue(q *request,owner string)result{
	access,refresh:=secret(),secret()
	v:=model.Session{ID:digest(access),InstallationID:owner,AccessHash:digest(access),RefreshHash:digest(refresh),AccessExpires:now().Add(15*time.Minute),RefreshExpires:now().Add(30*24*time.Hour)}
	save(q.q,"auth_sessions",v.ID,owner,v)
	return ok(map[string]any{"accessToken":access,"refreshToken":refresh,"expiresIn":900})
}
func(s *Server)refreshSession(q *request,token string)model.Session{
	if len(token)<32||len(token)>128{fail(401,"UNAUTHORIZED","Invalid refresh token")}
	var id string
	e:=q.q.QueryRow("SELECT id FROM auth_sessions WHERE json_extract(CAST(data AS TEXT),'$.refreshHash')=?",digest(token)).Scan(&id)
	if db.Missing(e){fail(401,"UNAUTHORIZED","Invalid refresh token")};check(e)
	v:=get[model.Session](q.q,"auth_sessions",id)
	if !now().Before(v.RefreshExpires){fail(401,"UNAUTHORIZED","Refresh token expired")}
	return v
}
func(s *Server)authRoutes(){
	s.route("POST "+prefix+"/auth/installations",false,func(q *request)result{
		var in struct{InstallationID,PublicKey string};decode(q.r,&in)
		if !validID(in.InstallationID){invalid("Invalid installation ID")};if _,e:=key(in.PublicKey);e!=nil{invalid("Invalid public key")}
		v,e:=db.Get[model.Installation](q.q,"installations",in.InstallationID)
		if e==nil&&v.PublicKey!=in.PublicKey{conflict("Installation already exists")};if e!=nil&&!db.Missing(e){check(e)}
		v=model.Installation{ID:in.InstallationID,PublicKey:in.PublicKey,Challenge:secret(),ChallengeID:secret(),ExpiresAt:now().Add(2*time.Minute)}
		save(q.q,"installations",v.ID,v.ID,v)
		return created(map[string]any{"installationId":v.ID,"challenge":v.Challenge,"challengeId":v.ChallengeID})
	})
	s.route("POST "+prefix+"/auth/token",false,func(q *request)result{
		var in struct{InstallationID,ChallengeID,Signature string};decode(q.r,&in)
		v,e:=db.Get[model.Installation](q.q,"installations",in.InstallationID)
		if db.Missing(e){fail(401,"UNAUTHORIZED","Invalid challenge")};check(e)
		if v.Challenge==""||v.ChallengeID!=in.ChallengeID||!now().Before(v.ExpiresAt)||!verify(v.PublicKey,"smart-home/install/v1\n"+v.ID+"\n"+v.ChallengeID+"\n"+v.Challenge,in.Signature){fail(401,"UNAUTHORIZED","Invalid challenge signature")}
		v.Challenge="";v.ChallengeID="";save(q.q,"installations",v.ID,v.ID,v)
		return s.issue(q,v.ID)
	})
	s.route("POST "+prefix+"/auth/refresh",false,func(q *request)result{
		var in struct{RefreshToken string};decode(q.r,&in);v:=s.refreshSession(q,in.RefreshToken);check(db.Delete(q.q,"auth_sessions",v.ID))
		q.after=append(q.after,func(){s.disconnectClientToken(v.ID)})
		return s.issue(q,v.InstallationID)
	})
	s.route("POST "+prefix+"/auth/revoke",false,func(q *request)result{
		var in struct{RefreshToken string};decode(q.r,&in);v:=s.refreshSession(q,in.RefreshToken);check(db.Delete(q.q,"auth_sessions",v.ID))
		q.after=append(q.after,func(){s.disconnectClientToken(v.ID)});return ok(map[string]bool{"revoked":true})
	})
}
func(s *Server)homeRoutes(){
	s.route("GET "+prefix+"/homes",true,func(q *request)result{return ok(map[string]any{"items":list[model.Home](q.q,"homes",&q.owner)})})
	s.route("POST "+prefix+"/homes",true,func(q *request)result{
		var in struct{Name string};decode(q.r,&in);v:=model.Home{ID:secret(),OwnerID:q.owner,Name:name(in.Name),CreatedAt:now(),UpdatedAt:now()};save(q.q,"homes",v.ID,q.owner,v);return created(v)
	})
	s.route("PATCH "+prefix+"/homes/{id}",true,func(q *request)result{
		v:=q.home(q.id());var in struct{Name string};decode(q.r,&in);v.Name=name(in.Name);v.UpdatedAt=now();save(q.q,"homes",v.ID,q.owner,v);return ok(v)
	})
	s.route("DELETE "+prefix+"/homes/{id}",true,func(q *request)result{
		v:=q.home(q.id());if len(list[model.Device](q.q,"devices",&v.ID))>0||len(list[model.Room](q.q,"rooms",&v.ID))>0{conflict("Move or remove devices and rooms first")}
		check(db.DeleteChildren(q.q,"provisioning_sessions",v.ID));s.automationRemoveHome(q,v.ID);check(db.Delete(q.q,"homes",v.ID));return ok(map[string]bool{"deleted":true})
	})
	s.route("GET "+prefix+"/homes/{id}/rooms",true,func(q *request)result{v:=q.home(q.id());return ok(map[string]any{"items":list[model.Room](q.q,"rooms",&v.ID)})})
	s.route("POST "+prefix+"/homes/{id}/rooms",true,func(q *request)result{
		h:=q.home(q.id());var in struct{Name,Icon string;SortOrder int64};decode(q.r,&in)
		v:=model.Room{ID:secret(),HomeID:h.ID,Name:name(in.Name),Icon:in.Icon,SortOrder:in.SortOrder,CreatedAt:now(),UpdatedAt:now()};save(q.q,"rooms",v.ID,h.ID,v);return created(v)
	})
	s.route("PATCH "+prefix+"/rooms/{id}",true,func(q *request)result{
		v:=q.room(q.id());var in struct{Name,Icon *string;SortOrder *int64};decode(q.r,&in);if in.Name!=nil{v.Name=name(*in.Name)};if in.Icon!=nil{v.Icon=*in.Icon};if in.SortOrder!=nil{v.SortOrder=*in.SortOrder};v.UpdatedAt=now();save(q.q,"rooms",v.ID,v.HomeID,v);return ok(v)
	})
	s.route("DELETE "+prefix+"/rooms/{id}",true,func(q *request)result{
		v:=q.room(q.id());for _,d:=range list[model.Device](q.q,"devices",&v.HomeID){if d.RoomID!=nil&&*d.RoomID==v.ID{conflict("Move devices out of this room first")}}
		for _,p:=range list[storedProvision](q.q,"provisioning_sessions",&v.HomeID){if p.RoomID!=nil&&*p.RoomID==v.ID&&p.Status!="COMPLETED"&&p.Status!="CANCELLED"&&now().Before(p.ExpiresAt){conflict("Cancel active provisioning first")}}
		check(db.Delete(q.q,"rooms",v.ID));return ok(map[string]bool{"deleted":true})
	})
}
type storedProvision struct{model.ProvisioningSession; ClaimDigest string}
func diagnosticID(value string) string {
	if len(value) <= 8 { return value }
	return value[:8]
}
func(q *request)provision(id string)storedProvision{v:=get[storedProvision](q.q,"provisioning_sessions",id);q.home(v.HomeID);return v}
func(s *Server)provisionRoutes(){
	s.route("GET "+prefix+"/provisioning/sessions",true,func(q *request)result{
		items:=[]model.ProvisioningSession{}
		for _,h:=range list[model.Home](q.q,"homes",&q.owner){
			for _,p:=range list[storedProvision](q.q,"provisioning_sessions",&h.ID){
				if p.Status!="PENDING"&&p.Status!="REGISTERED"&&p.Status!="EXPIRED"{continue}
				if p.Status=="PENDING"&&!now().Before(p.ExpiresAt){p.Status="EXPIRED"}
				items=append(items,p.ProvisioningSession)
			}
		}
		sort.Slice(items,func(i,j int)bool{return items[i].CreatedAt.After(items[j].CreatedAt)})
		return ok(map[string]any{"items":items})
	})
	s.route("POST "+prefix+"/provisioning/sessions",true,func(q *request)result{
		var in struct{HomeID,HardwareID,OwnershipProof string;RoomID *string};decode(q.r,&in)
		q.home(in.HomeID);q.validateRoom(in.HomeID,in.RoomID)
		e,exists:=s.enrollment[in.HardwareID];if !exists||subtle.ConstantTimeCompare([]byte(e.OwnershipHash),[]byte(digest(in.OwnershipProof)))!=1{fail(403,"INVALID_DEVICE_PROOF","Invalid ownership proof")}
		for _,d:=range list[model.Device](q.q,"devices",nil){if d.HardwareID==in.HardwareID{conflict("Device is already bound or pending completion")}}
		for _,p:=range list[storedProvision](q.q,"provisioning_sessions",nil){if p.HardwareID==in.HardwareID&&p.Status!="CANCELLED"&&p.Status!="COMPLETED"&&now().Before(p.ExpiresAt){conflict("Provisioning session already active")}}
		token:=secret();p:=storedProvision{ProvisioningSession:model.ProvisioningSession{ID:secret(),HardwareID:in.HardwareID,HomeID:in.HomeID,RoomID:in.RoomID,Status:"PENDING",CreatedAt:now(),ExpiresAt:now().Add(5*time.Minute)},ClaimDigest:digest(token)}
		save(q.q,"provisioning_sessions",p.ID,p.HomeID,p)
		return created(map[string]any{"sessionId":p.ID,"claimToken":token,"expiresAt":p.ExpiresAt})
	})
	s.route("GET "+prefix+"/provisioning/sessions/{id}",true,func(q *request)result{p:=q.provision(q.id());if now().After(p.ExpiresAt)&&p.Status=="PENDING"{p.Status="EXPIRED"};slog.Info("provisioning session queried","session",diagnosticID(p.ID),"status",p.Status,"hardware_id",p.HardwareID,"home",diagnosticID(p.HomeID),"device",func()string{if p.DeviceID==nil{return ""};return diagnosticID(*p.DeviceID)}());return ok(p.ProvisioningSession)})
	s.route("POST "+prefix+"/provisioning/sessions/{id}/retry",true,func(q *request)result{
		p:=q.provision(q.id());if p.DeviceID!=nil||p.Status=="COMPLETED"||p.Status=="CANCELLED"{conflict("Session cannot be retried")};q.validateRoom(p.HomeID,p.RoomID)
		for _,other:=range list[storedProvision](q.q,"provisioning_sessions",nil){if other.ID!=p.ID&&other.HardwareID==p.HardwareID&&other.Status=="PENDING"&&now().Before(other.ExpiresAt){conflict("Another session is active")}}
		token:=secret();p.Status="PENDING";p.ClaimDigest=digest(token);p.ExpiresAt=now().Add(5*time.Minute);save(q.q,"provisioning_sessions",p.ID,p.HomeID,p)
		return ok(map[string]any{"claimToken":token,"expiresAt":p.ExpiresAt})
	})
	s.route("POST "+prefix+"/provisioning/sessions/{id}/complete",true,func(q *request)result{
		p:=q.provision(q.id());var in struct{DeviceID string};decode(q.r,&in)
		if p.DeviceID==nil||*p.DeviceID!=in.DeviceID||p.Status=="CANCELLED"{conflict("Device has not registered in this session")}
		d:=q.device(in.DeviceID)
		// Provisioning completion is an ownership/binding operation, not a
		// realtime connectivity check. Registration already authenticated the
		// device using its enrolled Ed25519 key and consumed the claim token.
		// A device may be offline immediately after registration (for example,
		// while its WebSocket reconnects); that must not block adding it to a
		// home. Online state remains independently reported by the device socket.
		if p.Status!="COMPLETED"{t:=now();p.Status="COMPLETED";p.CompletedAt=&t;p.ClaimDigest="";save(q.q,"provisioning_sessions",p.ID,p.HomeID,p)}
		return ok(map[string]any{"device":d,"bindingStatus":p.Status})
	})
	s.route("DELETE "+prefix+"/provisioning/sessions/{id}",true,func(q *request)result{
		p:=q.provision(q.id());if p.Status=="COMPLETED"{conflict("Completed session cannot be cancelled")};if p.Status=="CANCELLED"{return ok(map[string]bool{"cancelled":true})}
		if p.DeviceID!=nil{s.removeDevice(q,q.device(*p.DeviceID))}
		p.Status="CANCELLED";p.ClaimDigest="";save(q.q,"provisioning_sessions",p.ID,p.HomeID,p);return ok(map[string]bool{"cancelled":true})
	})
	s.route("POST "+prefix+"/devices/register",false,func(q *request)result{
		var in struct{HardwareID,Model,FirmwareVersion,RegistrationProof,DevicePublicKey,SessionID,ClaimToken,Type string;ProtocolVersion int64;Capabilities []model.Capability};decode(q.r,&in)
		p:=get[storedProvision](q.q,"provisioning_sessions",in.SessionID)
		if p.Status!="PENDING"||!now().Before(p.ExpiresAt){fail(410,"SESSION_EXPIRED","Provisioning session expired or used")}
		e,exists:=s.enrollment[in.HardwareID]
		msg:="smart-home/device/v1\n"+in.HardwareID+"\n"+p.ID+"\n"+in.ClaimToken
		if !exists||p.HardwareID!=in.HardwareID||e.PublicKey!=in.DevicePublicKey||subtle.ConstantTimeCompare([]byte(p.ClaimDigest),[]byte(digest(in.ClaimToken)))!=1||!verify(e.PublicKey,msg,in.RegistrationProof){fail(403,"INVALID_DEVICE_PROOF","Invalid registration proof")}
		if in.ProtocolVersion!=1{fail(422,"FIRMWARE_INCOMPATIBLE","Protocol version 1 required")}
		if in.Model==""||in.FirmwareVersion==""||len(in.Capabilities)>64{invalid("Invalid device metadata")}
		for _,d:=range list[model.Device](q.q,"devices",nil){if d.HardwareID==in.HardwareID{conflict("Device already registered")}}
		if in.Type==""{in.Type="SMART_IRRIGATION"}
		if !validID(in.Type){invalid("Invalid device type")}
		if in.Type!="SMART_IRRIGATION"{seen:=map[string]bool{};for _,cap:=range in.Capabilities{if !validID(cap.Key)||seen[cap.Key]||(!cap.Readable&&!cap.Writable){invalid("Invalid or duplicate capability")};seen[cap.Key]=true;if cap.MinValue!=nil&&cap.MaxValue!=nil&&*cap.MinValue>*cap.MaxValue||cap.Step!=nil&&*cap.Step<=0{invalid("Invalid capability range")}}}
		d:=model.Device{ID:secret(),HardwareID:in.HardwareID,HomeID:p.HomeID,RoomID:p.RoomID,Name:in.Model,Type:in.Type,Model:in.Model,FirmwareVersion:in.FirmwareVersion,ProtocolVersion:in.ProtocolVersion,Capabilities:in.Capabilities,CreatedAt:now(),UpdatedAt:now()}
		token:=secret();save(q.q,"devices",d.ID,d.HomeID,d);save(q.q,"device_credentials",d.ID,d.ID,model.DeviceCredential{DeviceID:d.ID,TokenHash:digest(token),PublicKey:e.PublicKey})
		if d.IsSoil(){save(q.q,"device_configs",d.ID,d.ID,model.DefaultConfig(d.ID))}
		save(q.q,"device_states",d.ID,d.ID,model.DeviceState{DeviceID:d.ID,Properties:json.RawMessage("{}"),ReceivedAt:now()})
		p.DeviceID=&d.ID;p.Status="REGISTERED";p.ClaimDigest="";save(q.q,"provisioning_sessions",p.ID,p.HomeID,p)
		slog.Info("device registration accepted","session",diagnosticID(p.ID),"hardware_id",d.HardwareID,"home",diagnosticID(d.HomeID),"device",diagnosticID(d.ID),"firmware",d.FirmwareVersion)
		wsURL:=strings.Replace(s.publicURL,"https://","wss://",1)+prefix+"/ws/device"
		return created(map[string]any{"deviceId":d.ID,"deviceToken":token,"heartbeatInterval":15,"wsUrl":wsURL})
	})
}
func(s *Server)removeDevice(q *request,d model.Device){
	s.automationDisableRemovedDevice(q,d)
	for _,t:=range []string{"device_credentials","device_states","device_configs","devices"}{check(db.Delete(q.q,t,d.ID))}
	for _,t:=range []string{"device_commands","device_history"}{check(db.DeleteChildren(q.q,t,d.ID))}
	for _,p:=range list[storedProvision](q.q,"provisioning_sessions",&d.HomeID){if p.DeviceID!=nil&&*p.DeviceID==d.ID{p.Status="CANCELLED";p.ClaimDigest="";save(q.q,"provisioning_sessions",p.ID,p.HomeID,p)}}
	q.after=append(q.after,func(){if p:=s.devices[d.ID];p!=nil{delete(s.devices,d.ID);p.cancel()}})
}
func(s *Server)deviceRoutes(){
	s.route("GET "+prefix+"/devices",true,func(q *request)result{
		hid:=q.r.URL.Query().Get("homeId");if hid!=""{q.home(hid)}
		items:=[]model.Device{}
		for _,h:=range list[model.Home](q.q,"homes",&q.owner){if hid!=""&&hid!=h.ID{continue};for _,d:=range list[model.Device](q.q,"devices",&h.ID){
			rid,typ:=q.r.URL.Query().Get("roomId"),q.r.URL.Query().Get("type");if rid!=""&&(d.RoomID==nil||*d.RoomID!=rid)||typ!=""&&d.Type!=typ{continue};items=append(items,d)
		}}
		return ok(map[string]any{"items":items})
	})
	s.route("GET "+prefix+"/devices/{id}",true,func(q *request)result{d:=q.device(q.id());slog.Info("provisioning device queried","device",diagnosticID(d.ID),"hardware_id",d.HardwareID,"home",diagnosticID(d.HomeID));return ok(d)})
	s.route("PATCH "+prefix+"/devices/{id}",true,func(q *request)result{
		d:=q.device(q.id());var in struct{Name *string;HomeID json.RawMessage;RoomID json.RawMessage;SortOrder *int64};decode(q.r,&in)
		oldHome:=d.HomeID
		if in.HomeID!=nil {
			var target string
			if e:=json.Unmarshal(in.HomeID,&target);e!=nil||!validID(target){invalid("Invalid home ID")}
			q.home(target) // Both source and destination must belong to the authenticated installation.
			if target!=oldHome{d.HomeID=target;d.RoomID=nil}
		}
		if in.Name!=nil{d.Name=name(*in.Name)}
		if in.RoomID!=nil{if e:=json.Unmarshal(in.RoomID,&d.RoomID);e!=nil{invalid("Invalid room ID")}}
		q.validateRoom(d.HomeID,d.RoomID)
		if in.SortOrder!=nil{d.SortOrder=*in.SortOrder}
		if d.HomeID!=oldHome {
			// Preserve the completed binding record and its parent index. Never move an unfinished claim.
			for _,p:=range list[storedProvision](q.q,"provisioning_sessions",&oldHome){
				if p.DeviceID==nil||*p.DeviceID!=d.ID{continue}
				if p.Status!="COMPLETED"{conflict("Complete device provisioning before moving it")}
				p.HomeID=d.HomeID;p.RoomID=d.RoomID;save(q.q,"provisioning_sessions",p.ID,p.HomeID,p)
			}
			// Rules in the original home cannot continue controlling a moved device.
			s.automationDisableRemovedDevice(q,model.Device{ID:d.ID,HomeID:oldHome})
		}
		d.UpdatedAt=now();save(q.q,"devices",d.ID,d.HomeID,d);return ok(d)
	})
	s.route("DELETE "+prefix+"/devices/{id}",true,func(q *request)result{s.removeDevice(q,q.device(q.id()));return ok(map[string]bool{"unbound":true})})
	s.route("GET "+prefix+"/devices/{id}/state",true,func(q *request)result{d:=q.device(q.id());st:=get[model.DeviceState](q.q,"device_states",d.ID);st.Online=s.online(d.ID);return ok(st)})
	s.route("GET "+prefix+"/devices/{id}/capabilities",true,func(q *request)result{return ok(map[string]any{"items":q.device(q.id()).Capabilities})})
	s.route("GET "+prefix+"/devices/{id}/config",true,func(q *request)result{d:=q.device(q.id());if !d.IsSoil(){fail(422,"UNSUPPORTED_COMMAND","Device has no soil configuration")};c:=get[model.DeviceConfig](q.q,"device_configs",d.ID);if c.PowerMode==""{c.PowerMode="smart"};return ok(c)})
	s.route("GET "+prefix+"/commands/{id}",true,func(q *request)result{return ok(q.command(q.id()))})
	s.route("GET "+prefix+"/devices/{id}/commands",true,func(q *request)result{
		d:=q.device(q.id());limit,cursor:=page(q.r);items:=[]model.Command{}
		for _,v:=range list[model.Command](q.q,"device_commands",&d.ID){if v.ID>cursor{items=append(items,v)}}
		next:="";if len(items)>limit{items=items[:limit];next=items[len(items)-1].ID};return ok(map[string]any{"items":items,"nextCursor":next})
	})
	s.route("GET "+prefix+"/devices/{id}/history",true,func(q *request)result{
		d:=q.device(q.id());limit,cursor:=page(q.r);v:=q.r.URL.Query();start,end:=now().Add(-24*time.Hour),now()
		var e error;if v.Get("startTime")!=""{start,e=time.Parse(time.RFC3339,v.Get("startTime"));if e!=nil{invalid("Invalid startTime")}};if v.Get("endTime")!=""{end,e=time.Parse(time.RFC3339,v.Get("endTime"));if e!=nil{invalid("Invalid endTime")}}
		if end.Before(start)||end.Sub(start)>31*24*time.Hour{invalid("Invalid history range")}
		items:=[]model.History{};for _,h:=range list[model.History](q.q,"device_history",&d.ID){if h.ID>cursor&&!h.RecordedAt.Before(start)&&!h.RecordedAt.After(end)&&(v.Get("metric")==""||v.Get("metric")==h.Metric){items=append(items,h)}}
		sort.Slice(items,func(i,j int)bool{return items[i].ID<items[j].ID});next:="";if len(items)>limit{items=items[:limit];next=items[len(items)-1].ID};return ok(map[string]any{"items":items,"nextCursor":next})
	})
	s.commandRoutes()
}
func page(r *http.Request)(int,string){n:=100;if x:=r.URL.Query().Get("limit");x!=""{v,e:=strconv.Atoi(x);if e!=nil||v<1||v>500{invalid("Invalid limit")};n=v};return n,r.URL.Query().Get("cursor")}
