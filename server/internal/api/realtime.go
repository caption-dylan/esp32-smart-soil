package api

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
	db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

type peer struct{
	conn *websocket.Conn
	ctx context.Context
	cancel context.CancelFunc
	out chan model.Message
	lastSeen time.Time
	ready bool
	bootID string
	tokenHash string
	owner string
}
func newPeer(s *Server,c *websocket.Conn,hash string)*peer{
	ctx,cancel:=context.WithCancel(s.ctx);c.SetReadLimit(32768)
	return &peer{conn:c,ctx:ctx,cancel:cancel,out:make(chan model.Message,32),lastSeen:now(),tokenHash:hash}
}
func message(typ,id string,v any)model.Message{return model.Message{Type:typ,DeviceID:id,MessageID:secret(),Timestamp:now(),Payload:raw(v)}}
func(s *Server)online(id string)bool{p:=s.devices[id];return p!=nil&&p.ready&&p.ctx.Err()==nil&&time.Since(p.lastSeen)<45*time.Second}
func(s *Server)send(p *peer,m model.Message){
	if p.ctx.Err()!=nil{return}
	select{case p.out<-m:default:p.cancel()}
}
func(s *Server)broadcast(id,typ string,v any){
	d,e:=db.Get[model.Device](s.store.DB,"devices",id);if e!=nil{return}
	h,e:=db.Get[model.Home](s.store.DB,"homes",d.HomeID);if e!=nil{return}
	m:=message(typ,id,v)
	for p,owner:=range s.clients{if owner==h.OwnerID{
		if session,e:=db.Get[model.Session](s.store.DB,"auth_sessions",p.tokenHash);e==nil&&now().Before(session.AccessExpires){s.send(p,m)}else{p.cancel()}
	}}
}
func(s *Server)disconnectClientToken(hash string){for p:=range s.clients{if p.tokenHash==hash{p.cancel()}}}
func(p *peer)writer(){
	defer p.cancel()
	for{select{
	case <-p.ctx.Done():return
	case m:=<-p.out:
		if m.Type=="COMMAND"{var v model.Command;if json.Unmarshal(m.Payload,&v)!=nil||!now().Before(v.ExpiresAt){continue}}
		ctx,cancel:=context.WithTimeout(p.ctx,5*time.Second);e:=wsjson.Write(ctx,p.conn,m);cancel();if e!=nil{return}
	}}
}
func(s *Server)deviceSocket(w http.ResponseWriter,r *http.Request){
	defer recoverHTTP(w)
	id:=r.Header.Get("X-Device-ID");token:=bearer(r);hash:=digest(token)
	if !s.authorizeDevice(r,id,hash){fail(401,"UNAUTHORIZED","Invalid device credentials")}
	c,e:=websocket.Accept(w,r,nil);if e!=nil{return}
	p:=newPeer(s,c,hash);defer p.cancel();defer c.CloseNow()
	s.mu.Lock()
	cred,e:=db.Get[model.DeviceCredential](s.store.DB,"device_credentials",id)
	if e!=nil||cred.TokenHash!=hash{s.mu.Unlock();return}
	if old:=s.devices[id];old!=nil{old.cancel()}
	s.devices[id]=p
	s.mu.Unlock()
	defer func(){s.mu.Lock();defer s.mu.Unlock();if s.devices[id]==p{delete(s.devices,id);s.markOffline(id)}}()
	go p.writer()
	for{
		var m model.Message
		if e:=wsjson.Read(p.ctx,c,&m);e!=nil{return}
		if !s.deviceMessage(id,p,m){return}
	}
}
func(s *Server)authorizeDevice(r *http.Request,id,hash string)bool{
	s.mu.Lock();defer s.mu.Unlock();s.limit(r)
	v,e:=db.Get[model.DeviceCredential](s.store.DB,"device_credentials",id)
	if e!=nil||v.TokenHash!=hash{
		slog.Warn("device websocket authentication rejected",
			"device",diagnosticID(id),
			"credential_found",e==nil,
			"token_match",e==nil&&v.TokenHash==hash,
			"remote_addr",r.RemoteAddr)
		return false
	}
	return true
}
func(s *Server)clientSocket(w http.ResponseWriter,r *http.Request){
	defer recoverHTTP(w)
	token:=bearer(r);hash:=digest(token)
	owner:=func()string{s.mu.Lock();defer s.mu.Unlock();s.limit(r);return s.authenticate(s.store.DB,token)}()
	c,e:=websocket.Accept(w,r,nil);if e!=nil{return}
	p:=newPeer(s,c,hash);p.owner=owner;defer p.cancel();defer c.CloseNow()
	s.mu.Lock()
	session,e:=db.Get[model.Session](s.store.DB,"auth_sessions",hash)
	if e!=nil||!now().Before(session.AccessExpires){s.mu.Unlock();return}
	s.clients[p]=owner;s.mu.Unlock()
	defer func(){s.mu.Lock();delete(s.clients,p);s.mu.Unlock()}()
	go p.writer()
	for{var m model.Message;if e:=wsjson.Read(p.ctx,c,&m);e!=nil{return}
		if m.Type=="HEARTBEAT"{s.send(p,message("HEARTBEAT_ACK","",map[string]any{"serverTime":now()}))}
	}
}
func(s *Server)deviceMessage(id string,p *peer,m model.Message)(keep bool){
	s.mu.Lock();defer s.mu.Unlock()
	if s.devices[id]!=p||p.ctx.Err()!=nil{return false}
	defer func(){if v:=recover();v!=nil{code:="STORAGE_ERROR";if x,ok:=v.(problem);ok{code=x.Code}else{slog.Error("device message failed","error",fmt.Sprint(v))}
		s.send(p,message("ERROR",id,map[string]string{"code":code,"messageId":m.MessageID}));keep=true}}()
	cred:=get[model.DeviceCredential](s.store.DB,"device_credentials",id);if cred.TokenHash!=p.tokenHash{return false}
	if m.DeviceID!=id||!validID(m.MessageID){invalid("Invalid message envelope")}
	if !p.ready&&m.Type!="HELLO"{invalid("HELLO required before other messages")}
	switch m.Type{
	case "HELLO":
		if p.ready{invalid("HELLO already received")}
		var hello struct{FirmwareVersion string;State model.DeviceState}
		if json.Unmarshal(m.Payload,&hello)!=nil||hello.FirmwareVersion==""{invalid("Invalid HELLO")}
		if !validID(hello.State.BootID){invalid("Invalid boot ID")}
        previous:=get[model.DeviceState](s.store.DB,"device_states",id)
        // Reflashing keeps the device ID; record the authenticated HELLO
        // firmware version to reject schedule requests to legacy firmware.
        device:=get[model.Device](s.store.DB,"devices",id)
        if device.FirmwareVersion!=hello.FirmwareVersion {
            device.FirmwareVersion=hello.FirmwareVersion
            device.UpdatedAt=now()
            save(s.store.DB,"devices",device.ID,device.HomeID,device)
        }
		p.bootID=hello.State.BootID
		st:=s.reportState(id,p,hello.State,true)
		p.ready=true;p.lastSeen=now()
		s.automationOnState(id,previous,st,now())
		s.send(p,message("HEARTBEAT_ACK",id,map[string]any{"serverTime":now(),"heartbeatInterval":15}))
		s.broadcast(id,"DEVICE_ONLINE",st);s.broadcast(id,"STATE_CHANGED",st)
	case "HEARTBEAT":
		p.lastSeen=now();s.send(p,message("HEARTBEAT_ACK",id,map[string]any{"serverTime":now()}))
	case "STATE_REPORT":
		var st model.DeviceState;if json.Unmarshal(m.Payload,&st)!=nil{invalid("Invalid state")}
		st=s.reportState(id,p,st,false);p.lastSeen=now();s.broadcast(id,"STATE_CHANGED",st)
	case "COMMAND_ACK","COMMAND_RESULT":
		var v struct{CommandID,Status,ErrorCode string}
		if json.Unmarshal(m.Payload,&v)!=nil{invalid("Invalid command result")}
		cmd:=s.commandResult(id,v.CommandID,m.Type,v.Status,v.ErrorCode);p.lastSeen=now();s.broadcast(id,"COMMAND_CHANGED",cmd)
	case "CONFIG_REPORT":
		if !get[model.Device](s.store.DB,"devices",id).IsSoil(){fail(422,"UNSUPPORTED_COMMAND","Device has no soil configuration")}
		var v model.DeviceConfig
		if json.Unmarshal(m.Payload,&v)!=nil||v.DeviceID!=id{invalid("Invalid configuration report")}
		validateConfig(v)
		desired:=get[model.DeviceConfig](s.store.DB,"device_configs",id)
		if v.Version>desired.Version||v.Version<1{conflict("Unexpected configuration version")}
		st:=get[model.DeviceState](s.store.DB,"device_states",id)
		if v.Version>=st.ConfigVersion{st.ConfigVersion=v.Version;save(s.store.DB,"device_states",id,id,st);s.broadcast(id,"STATE_CHANGED",st)}
		p.lastSeen=now()
	default:fail(422,"UNSUPPORTED_COMMAND","Unknown message type")
	}
	return true
}
func(s *Server)reportState(id string,p *peer,st model.DeviceState,hello bool)model.DeviceState{
	if st.DeviceID!=id||st.BootID!=p.bootID||st.Sequence<0||st.UptimeSeconds<0||st.ConfigVersion<0{invalid("Invalid state identity")}
	var props map[string]json.RawMessage
	if json.Unmarshal(st.Properties,&props)!=nil||props==nil{invalid("Invalid properties")}
	d:=get[model.Device](s.store.DB,"devices",id)
	metrics:=map[string]float64{}
	if d.IsSoil(){
		if b,ok:=props["soilMoisture"];ok{var n *float64;if json.Unmarshal(b,&n)!=nil||n==nil||*n<0||*n>100{invalid("Invalid soil moisture")};metrics["soilMoisture"]=*n}
	}else{
		for _,cap:=range d.Capabilities{
			b,ok:=props[cap.Key];if !ok||!cap.Readable||string(b)=="null"{continue}
			if !cap.Accepts(b){invalid("Invalid capability value")}
			if cap.Numeric(){var n float64;check(json.Unmarshal(b,&n));metrics[cap.Key]=n}
		}
	}
	tx,e:=s.store.DB.Begin();check(e);defer tx.Rollback()
	prev:=get[model.DeviceState](tx,"device_states",id)
	if prev.BootID==st.BootID&&st.Sequence<=prev.Sequence{
		if hello&&st.Sequence==prev.Sequence{prev.Online=true;save(tx,"device_states",id,id,prev);check(tx.Commit());return prev}
		conflict("Stale state sequence")
	}
	st.Online=true;st.ReceivedAt=now()
	save(tx,"device_states",id,id,st)
	for metric,value:=range metrics{
		bucket:=st.ReceivedAt.Truncate(time.Minute)
		h:=model.History{ID:fmt.Sprintf("%020d-%s-%s",bucket.Unix(),id,metric),DeviceID:id,Metric:metric,Value:value,RecordedAt:bucket}
		var n int;check(tx.QueryRow("SELECT count(*) FROM device_history WHERE id=?",h.ID).Scan(&n));if n==0{save(tx,"device_history",h.ID,id,h)}
	}
	check(tx.Commit());if !hello{s.automationOnState(id,prev,st,st.ReceivedAt)};return st
}
func(s *Server)commandResult(id,cmdID,typ,status,errorCode string)model.Command{
	cmd:=get[model.Command](s.store.DB,"device_commands",cmdID);if cmd.DeviceID!=id{forbidden()}
	if terminal(cmd.Status){return cmd}
	t:=now()
	if !t.Before(cmd.ExpiresAt){cmd.Status="TIMEOUT";cmd.CompletedAt=&t;code:="COMMAND_TIMEOUT";cmd.ErrorCode=&code
	}else if typ=="COMMAND_ACK"{
		switch status{case "ACKNOWLEDGED","EXECUTING":if cmd.Status=="SENT"||cmd.Status=="ACKNOWLEDGED"{cmd.Status=status;cmd.AcknowledgedAt=&t}
		case "FAILED":cmd.Status="FAILED";cmd.CompletedAt=&t
		default:invalid("Invalid acknowledgement status")}
	}else{
		if status!="SUCCESS"&&status!="FAILED"{invalid("Invalid execution result")};cmd.Status=status;cmd.CompletedAt=&t
	}
	if cmd.Status=="FAILED"{if errorCode==""{errorCode="DEVICE_EXECUTION_FAILED"};cmd.ErrorCode=&errorCode}
	save(s.store.DB,"device_commands",cmd.ID,id,cmd);s.automationCommandUpdated(cmd);return cmd
}
func(s *Server)markOffline(id string){
	v,e:=db.Get[model.DeviceState](s.store.DB,"device_states",id)
	if e!=nil||!v.Online{return}
	before:=v;v.Online=false
	if e=db.Put(s.store.DB,"device_states",id,id,v);e==nil{s.automationOnState(id,before,v,now());s.broadcast(id,"DEVICE_OFFLINE",v)}
}
func(s *Server)sweepLoop(){
	ticker:=time.NewTicker(time.Second);defer ticker.Stop();lastCleanup:=time.Time{}
	for{select{case <-s.ctx.Done():return;case <-ticker.C:
		func(){s.mu.Lock();defer s.mu.Unlock();defer func(){if v:=recover();v!=nil{slog.Error("maintenance failed","error",fmt.Sprint(v))}}()
			t:=now()
			for id,p:=range s.devices{if t.Sub(p.lastSeen)>=45*time.Second||p.ctx.Err()!=nil{delete(s.devices,id);p.cancel();s.markOffline(id)}}
			for p:=range s.clients{v,e:=db.Get[model.Session](s.store.DB,"auth_sessions",p.tokenHash);if e!=nil||!t.Before(v.AccessExpires)||p.ctx.Err()!=nil{p.cancel();delete(s.clients,p)}}
			s.expireCommands(t)
			if t.Unix()%5==0{s.automationTick(t)}
			if t.Sub(lastCleanup)>=time.Hour{lastCleanup=t;s.cleanup(t)}
		}()
	}}
}
func(s *Server)expireCommands(t time.Time){
	rows,e:=s.store.DB.Query("SELECT data FROM device_commands WHERE json_extract(CAST(data AS TEXT),'$.status') IN ('SENT','PENDING','ACKNOWLEDGED','EXECUTING')")
	check(e);pending:=[]model.Command{}
	for rows.Next(){var b []byte;var c model.Command;if e=rows.Scan(&b);e!=nil{rows.Close();check(e)};if e=json.Unmarshal(b,&c);e!=nil{rows.Close();check(e)};if !t.Before(c.ExpiresAt){pending=append(pending,c)}}
	e=rows.Err();rows.Close();check(e)
	for _,c:=range pending{c.Status="TIMEOUT";c.CompletedAt=&t;code:="COMMAND_TIMEOUT";c.ErrorCode=&code;save(s.store.DB,"device_commands",c.ID,c.DeviceID,c);s.automationCommandUpdated(c);s.broadcast(c.DeviceID,"COMMAND_CHANGED",c)}
}
func(s *Server)cleanup(t time.Time){
	_,e:=s.store.DB.Exec("DELETE FROM device_history WHERE updated < ?",t.Add(-30*24*time.Hour).UnixMilli());check(e)
	s.automationCleanup(t)
	sessions:=list[model.Session](s.store.DB,"auth_sessions",nil)
	for _,v:=range sessions{if !t.Before(v.RefreshExpires){check(db.Delete(s.store.DB,"auth_sessions",v.ID))}}
}
