package api

import (
    "encoding/json"
    "fmt"
    "sort"
    "time"

    "github.com/caption-dylan/esp32-smart-soil/server/internal/model"
    db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

// Rules are deliberately device-neutral. All device writes still go through the
// existing capability validation, command queue and firmware safety controller.
type automationTrigger struct {
    Type string `json:"type"`
    DeviceID string `json:"deviceId,omitempty"`
    Key string `json:"key,omitempty"`
    Op string `json:"op,omitempty"`
    Value json.RawMessage `json:"value,omitempty"`
    At string `json:"at,omitempty"`
    Weekdays []int `json:"weekdays,omitempty"`
    IntervalSeconds int64 `json:"intervalSeconds,omitempty"`
    Event string `json:"event,omitempty"`
}
type automationCondition struct {
    DeviceID string `json:"deviceId"`
    Key string `json:"key"`
    Op string `json:"op"`
    Value json.RawMessage `json:"value"`
}
type automationAction struct {
    Type string `json:"type"`
    DeviceID string `json:"deviceId,omitempty"`
    Params json.RawMessage `json:"params,omitempty"`
    Message string `json:"message,omitempty"`
}
type automationWindow struct {
    From string `json:"from"`
    To string `json:"to"`
}
type automationRule struct {
    ID string `json:"id"`
    HomeID string `json:"homeId"`
    Name string `json:"name"`
    Enabled bool `json:"enabled"`
    Trigger automationTrigger `json:"trigger"`
    Conditions []automationCondition `json:"conditions"`
    Actions []automationAction `json:"actions"`
    CooldownSeconds int64 `json:"cooldownSeconds"`
    MaxPerDay int `json:"maxPerDay"`
    Window *automationWindow `json:"window,omitempty"`
    Timezone string `json:"timezone"`
    CreatedAt time.Time `json:"createdAt"`
    UpdatedAt time.Time `json:"updatedAt"`
    LastTriggeredAt *time.Time `json:"lastTriggeredAt,omitempty"`
    LastTriggerKey string `json:"lastTriggerKey,omitempty"`
    CountDay string `json:"countDay,omitempty"`
    DailyCount int `json:"dailyCount"`
}
type automationLog struct {
    ID string `json:"id"`
    HomeID string `json:"homeId"`
    RuleID string `json:"ruleId"`
    RuleName string `json:"ruleName"`
    ExecutionID string `json:"executionId"`
    DeviceID string `json:"deviceId,omitempty"`
    CommandID string `json:"commandId,omitempty"`
    Action string `json:"action"`
    Status string `json:"status"`
    Reason string `json:"reason,omitempty"`
    CreatedAt time.Time `json:"createdAt"`
    CompletedAt *time.Time `json:"completedAt,omitempty"`
}

func automationClock(r automationRule) *time.Location {
    if r.Timezone == "" { return time.Local }
    loc,e:=time.LoadLocation(r.Timezone)
    if e!=nil { return time.UTC } // Old rules must never crash the worker.
    return loc
}
func validClock(s string) bool {
    if len(s)!=5 || s[2]!=':' { return false }
    for _,i:=range []int{0,1,3,4} { if s[i]<'0'||s[i]>'9'{return false} }
    return s[:2]<"24"&&s[3:]<"60"
}
func validEventName(s string) bool {
    if len(s)<1||len(s)>64{return false}
    for _,c:=range s {if !(c>='a'&&c<='z'||c>='A'&&c<='Z'||c>='0'&&c<='9'||c=='.'||c=='-'||c=='_'){return false}}
    return true
}
func validComparator(s string)bool{return s=="=="||s=="!="||s==">"||s==">="||s=="<"||s=="<="}
func comparableJSON(b json.RawMessage)bool{
    if len(b)==0||string(b)=="null"{return false}
    var v any;if json.Unmarshal(b,&v)!=nil{return false}
    switch v.(type){case float64,bool,string:return true};return false
}
func canReadAutomation(d model.Device,key string) bool {
    switch key {case "online","errorCode","sensorHealthy","safetyLocked","pumpEnabled","soilMoisture":return d.IsSoil()||key=="online"||key=="errorCode"}
    for _,c:=range d.Capabilities{if c.Key==key&&c.Readable{return true}}
    return false
}
func (s *Server) validateAutomation(q *request,r *automationRule) {
    r.Name=name(r.Name)
    if r.Timezone==""{r.Timezone="UTC"}
    if _,e:=time.LoadLocation(r.Timezone);e!=nil{invalid("Invalid IANA timezone")}
    if r.CooldownSeconds<0||r.CooldownSeconds>2592000||r.MaxPerDay<0||r.MaxPerDay>1440{invalid("Invalid execution limits")}
    if r.Window!=nil&&(!validClock(r.Window.From)||!validClock(r.Window.To)){invalid("Invalid time window")}
    tr:=r.Trigger
    switch tr.Type {
    case "TIME":
        if !validClock(tr.At){invalid("Invalid schedule time")}
        if len(tr.Weekdays)>7{invalid("Too many weekdays")}
        seen:=map[int]bool{};for _,v:=range tr.Weekdays{if v<0||v>6||seen[v]{invalid("Invalid weekday")};seen[v]=true}
    case "INTERVAL":
        if tr.IntervalSeconds<60||tr.IntervalSeconds>2592000{invalid("Interval outside 60 seconds to 30 days")}
    case "STATE":
        d:=q.device(tr.DeviceID);if d.HomeID!=r.HomeID||!canReadAutomation(d,tr.Key)||!validComparator(tr.Op)||!comparableJSON(tr.Value){invalid("Invalid state trigger")}
    case "EVENT":
        if !validEventName(tr.Event){invalid("Invalid external event name")}
    case "MANUAL":
    default:invalid("Unsupported trigger type")
    }
    if len(r.Conditions)>12||len(r.Actions)<1||len(r.Actions)>12{invalid("Invalid condition/action count")}
    for _,c:=range r.Conditions{
        d:=q.device(c.DeviceID)
        if d.HomeID!=r.HomeID||!canReadAutomation(d,c.Key)||!validComparator(c.Op)||!comparableJSON(c.Value){invalid("Invalid condition")}
    }
    hasPumpStart:=false
    for _,a:=range r.Actions {
        if a.Type=="NOTIFY" {
            if len(a.Message)<1||len(a.Message)>256{invalid("Invalid notification message")}
            continue
        }
        d:=q.device(a.DeviceID)
        if d.HomeID!=r.HomeID{invalid("Action device belongs to a different home")}
        if a.Type!="SET_PUMP"&&a.Type!="SET_PROPERTY"&&a.Type!="REQUEST_STATE"{invalid("Unsupported automation action")}
        var cfg model.DeviceConfig
        if d.IsSoil(){cfg=get[model.DeviceConfig](q.q,"device_configs",d.ID)}
        validateCommand(d,cfg,commandInput{Action:a.Type,Params:a.Params})
        if a.Type=="SET_PUMP" {
            var p struct{Enabled bool;Interactive bool};_ = json.Unmarshal(a.Params,&p)
            if p.Interactive{invalid("Interactive pump starts are not allowed in automation")}
            if p.Enabled{hasPumpStart=true}
        }
    }
    // Keep safe limits even when an automation was created without them.
    if hasPumpStart {
        if r.CooldownSeconds<60{r.CooldownSeconds=60}
        if r.MaxPerDay==0{r.MaxPerDay=3}
    }
}
func (q *request) automation(id string) automationRule {
    r:=get[automationRule](q.q,"automation_rules",id)
    q.home(r.HomeID)
    return r
}
func (s *Server) automationRoutes(){
    s.route("GET "+prefix+"/homes/{id}/automation-statistics",true,func(q *request)result{
        h:=q.home(q.id())
        tz:=q.r.URL.Query().Get("timezone")
        if tz==""{tz="UTC"}
        loc,e:=time.LoadLocation(tz)
        if e!=nil{invalid("Invalid IANA timezone")}
        logs:=list[automationLog](q.q,"automation_execution_logs",&h.ID)
        return ok(summarizeAutomation(logs,now(),loc))
    })
    s.route("GET "+prefix+"/homes/{id}/automations",true,func(q *request)result{
        h:=q.home(q.id());return ok(map[string]any{"items":list[automationRule](q.q,"automation_rules",&h.ID)})
    })
    s.route("POST "+prefix+"/homes/{id}/automations",true,func(q *request)result{
        h:=q.home(q.id())
        if len(list[automationRule](q.q,"automation_rules",&h.ID))>=128{fail(422,"AUTOMATION_LIMIT","Too many automations")}
        var r automationRule;decode(q.r,&r)
        if r.ID!=""||r.HomeID!=""||!r.CreatedAt.IsZero()||!r.UpdatedAt.IsZero(){invalid("Server-owned fields cannot be supplied")}
        r.ID=secret();r.HomeID=h.ID;r.CreatedAt=now();r.UpdatedAt=r.CreatedAt
        s.validateAutomation(q,&r);save(q.q,"automation_rules",r.ID,h.ID,r)
        return created(r)
    })
    s.route("PATCH "+prefix+"/automations/{id}",true,func(q *request)result{
        r:=q.automation(q.id())
        var p struct{
            Name *string `json:"name"`
            Enabled *bool `json:"enabled"`
            Trigger *automationTrigger `json:"trigger"`
            Conditions *[]automationCondition `json:"conditions"`
            Actions *[]automationAction `json:"actions"`
            CooldownSeconds *int64 `json:"cooldownSeconds"`
            MaxPerDay *int `json:"maxPerDay"`
            Window json.RawMessage `json:"window"`
            Timezone *string `json:"timezone"`
        }
        decode(q.r,&p)
        if p.Name!=nil{r.Name=*p.Name};if p.Enabled!=nil{r.Enabled=*p.Enabled}
        if p.Trigger!=nil{r.Trigger=*p.Trigger;r.LastTriggeredAt=nil;r.LastTriggerKey=""}
        if p.Conditions!=nil{r.Conditions=*p.Conditions};if p.Actions!=nil{r.Actions=*p.Actions}
        if p.CooldownSeconds!=nil{r.CooldownSeconds=*p.CooldownSeconds}
        if p.MaxPerDay!=nil{r.MaxPerDay=*p.MaxPerDay}
        if p.Window!=nil{if string(p.Window)=="null"{r.Window=nil}else{var w automationWindow;if json.Unmarshal(p.Window,&w)!=nil{invalid("Invalid time window")};r.Window=&w}}
        if p.Timezone!=nil{r.Timezone=*p.Timezone}
        s.validateAutomation(q,&r);r.UpdatedAt=now();save(q.q,"automation_rules",r.ID,r.HomeID,r)
        return ok(r)
    })
    s.route("DELETE "+prefix+"/automations/{id}",true,func(q *request)result{
        r:=q.automation(q.id());check(db.Delete(q.q,"automation_rules",r.ID))
        return ok(map[string]bool{"deleted":true})
    })
    s.route("POST "+prefix+"/automations/{id}/execute",true,func(q *request)result{
        r:=q.automation(q.id())
        if r.Trigger.Type!="MANUAL"{fail(422,"UNSUPPORTED_COMMAND","Only manual scenes can be executed directly")}
        logs:=s.executeAutomation(q,&r,"MANUAL",now(),"")
        return accepted(map[string]any{"items":logs})
    })
    s.route("GET "+prefix+"/homes/{id}/automation-logs",true,func(q *request)result{
        h:=q.home(q.id());n,_:=page(q.r)
        items:=list[automationLog](q.q,"automation_execution_logs",&h.ID)
        sort.Slice(items,func(i,j int)bool{return items[i].CreatedAt.After(items[j].CreatedAt)})
        if len(items)>n{items=items[:n]}
        return ok(map[string]any{"items":items})
    })
    // Integration hook for a trusted app/provider. This does not claim to
    // supply weather, solar calculations or background geofencing itself.
    s.route("POST "+prefix+"/homes/{id}/automation-events",true,func(q *request)result{
        h:=q.home(q.id());var in struct{Event string};decode(q.r,&in)
        if !validEventName(in.Event){invalid("Invalid event")}
        fired:=0;for _,r:=range list[automationRule](q.q,"automation_rules",&h.ID){
            if r.Enabled&&r.Trigger.Type=="EVENT"&&r.Trigger.Event==in.Event {
                s.executeAutomation(q,&r,"EVENT",now(),"");fired++
            }
        }
        return accepted(map[string]int{"matched":fired})
    })
}
func automationValue(st model.DeviceState,key string)(any,bool) {
    switch key {
    case "online":return st.Online,true
    case "errorCode":if st.ErrorCode==nil{return "",true};return *st.ErrorCode,true
    }
    if len(st.Properties)==0{return nil,false}
    var props map[string]json.RawMessage
    if json.Unmarshal(st.Properties,&props)!=nil{return nil,false}
    raw,exists:=props[key];if !exists||string(raw)=="null"{return nil,false}
    var v any
    if json.Unmarshal(raw,&v)!=nil{return nil,false}
    return v,true
}
func automationCompare(left any,op string,right json.RawMessage)bool{
    var want any;if json.Unmarshal(right,&want)!=nil{return false}
    if a,ok:=left.(float64);ok {if b,ok:=want.(float64);ok{
        switch op{case "==":return a==b;case "!=":return a!=b;case ">":return a>b;case ">=":return a>=b;case "<":return a<b;case "<=":return a<=b}
    }}
    if a,ok:=left.(bool);ok{if b,ok:=want.(bool);ok{if op=="=="{return a==b};if op=="!="{return a!=b}}}
    if a,ok:=left.(string);ok{if b,ok:=want.(string);ok{if op=="=="{return a==b};if op=="!="{return a!=b}}}
    return false
}
func stateMatches(st model.DeviceState,key,op string,want json.RawMessage)bool{
    value,ok:=automationValue(st,key);return ok&&automationCompare(value,op,want)
}
func (s *Server) automationConditions(q db.Query,r automationRule,t time.Time)string {
    local:=t.In(automationClock(r))
    if r.Window!=nil {
        clock:=local.Format("15:04");from,to:=r.Window.From,r.Window.To
        if from<=to&&!(clock>=from&&clock<=to)||from>to&&!(clock>=from||clock<=to){return "OUTSIDE_TIME_WINDOW"}
    }
    if r.LastTriggeredAt!=nil&&t.Sub(*r.LastTriggeredAt)<time.Duration(r.CooldownSeconds)*time.Second{return "COOLDOWN"}
    day:=local.Format("2006-01-02")
    if r.MaxPerDay>0&&r.CountDay==day&&r.DailyCount>=r.MaxPerDay{return "DAILY_LIMIT"}
    for _,c:=range r.Conditions{
        st,e:=db.Get[model.DeviceState](q,"device_states",c.DeviceID)
        if e!=nil||!s.online(c.DeviceID)||t.Sub(st.ReceivedAt)>45*time.Second{return "CONDITION_DEVICE_OFFLINE"}
        if !stateMatches(st,c.Key,c.Op,c.Value){return "CONDITION_NOT_MET"}
    }
    return ""
}
func (s *Server) automationSafeToStart(q db.Query,d model.Device)string{
    if !s.online(d.ID){return "DEVICE_OFFLINE"}
    st,e:=db.Get[model.DeviceState](q,"device_states",d.ID)
    if e!=nil||!st.Online||time.Since(st.ReceivedAt)>45*time.Second{return "STALE_DEVICE_STATE"}
    var props map[string]any
    if json.Unmarshal(st.Properties,&props)!=nil{return "INVALID_DEVICE_STATE"}
    if props["sensorHealthy"]!=true||props["safetyLocked"]!=false||props["pumpEnabled"]!=false||st.ErrorCode!=nil{return "PUMP_SAFETY_LOCKED"}
    cfg,e:=db.Get[model.DeviceConfig](q,"device_configs",d.ID)
    if e!=nil||cfg.Version!=st.ConfigVersion{return "CONFIG_NOT_APPLIED"}
    for _,cmd:=range list[model.Command](q,"device_commands",&d.ID){
        if cmd.Action=="SET_PUMP"&&!terminal(cmd.Status)&&now().Before(cmd.ExpiresAt){return "PUMP_COMMAND_PENDING"}
    }
    return ""
}
func (s *Server) dispatchAutomation(q *request,r automationRule,a automationAction)(id,reason string){
    if a.Type=="NOTIFY"{return "",""}
    d,e:=db.Get[model.Device](q.q,"devices",a.DeviceID)
    if e!=nil||d.HomeID!=r.HomeID{return "","DEVICE_REMOVED"}
    if !s.online(d.ID){return "","DEVICE_OFFLINE"}
    var cfg model.DeviceConfig
    if d.IsSoil(){cfg,e=db.Get[model.DeviceConfig](q.q,"device_configs",d.ID);if e!=nil{return "","DEVICE_CONFIG_MISSING"}}
    // The rule may predate a configuration or firmware capability change.
    var failure string
    func(){
        defer func(){if v:=recover();v!=nil{
            if p,ok:=v.(problem);ok{failure=p.Code}else{failure="INVALID_DEVICE_COMMAND"}
        }}()
        validateCommand(d,cfg,commandInput{Action:a.Type,Params:a.Params})
    }()
    if failure!=""{return "",failure}
    if a.Type=="SET_PUMP" {
        var p struct{Enabled bool;Interactive bool};_ = json.Unmarshal(a.Params,&p)
        if p.Interactive{return "","INTERACTIVE_PUMP_NOT_ALLOWED"}
        if p.Enabled{if code:=s.automationSafeToStart(q.q,d);code!=""{return "",code}}
    }
    commandID:=secret()
    func(){
        defer func(){if v:=recover();v!=nil{
            if p,ok:=v.(problem);ok{failure=p.Code}else{failure="DISPATCH_FAILED"}
        }}()
        s.enqueue(q,d,commandInput{CommandID:commandID,Action:a.Type,Params:a.Params})
    }()
    if failure!=""{return "",failure}
    return commandID,""
}
func (s *Server) executeAutomation(q *request,r *automationRule,reason string,t time.Time,triggerKey string)[]automationLog{
    if !r.Enabled{return nil}
    if triggerKey!=""&&r.LastTriggerKey==triggerKey{return nil}
    why:=s.automationConditions(q.q,*r,t)
    executionID:=secret()
    logs:=[]automationLog{}
    appendLog:=func(a automationAction,status,code,command string){
        log:=automationLog{ID:secret(),HomeID:r.HomeID,RuleID:r.ID,RuleName:r.Name,ExecutionID:executionID,
            DeviceID:a.DeviceID,CommandID:command,Action:a.Type,Status:status,Reason:code,CreatedAt:t}
        if status!="SENT"{log.CompletedAt=&t}
        save(q.q,"automation_execution_logs",log.ID,r.HomeID,log)
        logs=append(logs,log)
    }
    if triggerKey!=""{r.LastTriggerKey=triggerKey}
    if why!="" {
        appendLog(automationAction{Type:"RULE"}, "SKIPPED",why,"")
        r.UpdatedAt=t;save(q.q,"automation_rules",r.ID,r.HomeID,r)
        return logs
    }
    day:=t.In(automationClock(*r)).Format("2006-01-02")
    if r.CountDay!=day{r.CountDay=day;r.DailyCount=0}
    r.DailyCount++;r.LastTriggeredAt=&t
    r.UpdatedAt=t
    save(q.q,"automation_rules",r.ID,r.HomeID,r)
    for _,a:=range r.Actions {
        if a.Type=="NOTIFY"{
            appendLog(a,"SUCCESS",a.Message,"")
            continue
        }
        command,code:=s.dispatchAutomation(q,*r,a)
        if code!=""{appendLog(a,"FAILED",code,"")}else{appendLog(a,"SENT","",command)}
    }
    return logs
}
func (s *Server) triggerAutomation(r automationRule,reason string,t time.Time,key string){
    tx,e:=s.store.DB.Begin();if e!=nil{return}
    defer tx.Rollback()
    q:=&request{q:tx}
    home,e:=db.Get[model.Home](tx,"homes",r.HomeID);if e!=nil{return}
    q.owner=home.OwnerID
    // Re-read to discard a rule disabled/deleted since the trigger was found.
    current,e:=db.Get[automationRule](tx,"automation_rules",r.ID)
    if e!=nil||!current.Enabled{return}
    s.executeAutomation(q,&current,reason,t,key)
    if e=tx.Commit();e!=nil{return}
    for _,f:=range q.after{f()}
}
func (s *Server) automationTick(t time.Time) {
    rules,e:=db.List[automationRule](s.store.DB,"automation_rules",nil)
    if e!=nil{return}
    for _,r:=range rules{
        if !r.Enabled{continue}
        local:=t.In(automationClock(r))
        switch r.Trigger.Type{
        case "TIME":
            if local.Format("15:04")!=r.Trigger.At{continue}
            if len(r.Trigger.Weekdays)>0{
                found:=false;for _,w:=range r.Trigger.Weekdays{if w==int(local.Weekday()){found=true;break}}
                if !found{continue}
            }
            key:="TIME:"+local.Format("2006-01-02T15:04")
            if r.LastTriggerKey!=key{s.triggerAutomation(r,"TIME",t,key)}
        case "INTERVAL":
            last:=r.CreatedAt;if r.LastTriggeredAt!=nil{last=*r.LastTriggeredAt}
            if t.Sub(last)>=time.Duration(r.Trigger.IntervalSeconds)*time.Second{
                // One attempt per interval: missed executions are not replayed.
                key:=fmt.Sprintf("INTERVAL:%d",t.Unix()/r.Trigger.IntervalSeconds)
                if r.LastTriggerKey!=key{s.triggerAutomation(r,"INTERVAL",t,key)}
            }
        }
    }
}
func (s *Server) automationOnState(id string,before,after model.DeviceState,t time.Time) {
    d,e:=db.Get[model.Device](s.store.DB,"devices",id);if e!=nil{return}
    rules,e:=db.List[automationRule](s.store.DB,"automation_rules",&d.HomeID);if e!=nil{return}
    for _,r:=range rules{
        tr:=r.Trigger
        if r.Enabled&&tr.Type=="STATE"&&tr.DeviceID==id&&
            !stateMatches(before,tr.Key,tr.Op,tr.Value)&&stateMatches(after,tr.Key,tr.Op,tr.Value){
            s.triggerAutomation(r,"STATE",t,"")
        }
    }
}
func (s *Server) automationCommandUpdated(cmd model.Command){
    rows,e:=s.store.DB.Query("SELECT data FROM automation_execution_logs WHERE json_extract(CAST(data AS TEXT),'$.commandId')=?",cmd.ID)
    if e!=nil{return}
    ids:=[]string{};for rows.Next(){var b []byte;var v automationLog;if rows.Scan(&b)==nil&&json.Unmarshal(b,&v)==nil{ids=append(ids,v.ID)}}
    rows.Close()
    for _,id:=range ids{
        v,e:=db.Get[automationLog](s.store.DB,"automation_execution_logs",id);if e!=nil{continue}
        v.Status=cmd.Status
        if cmd.ErrorCode!=nil{v.Reason=*cmd.ErrorCode}
        if terminal(cmd.Status){v.CompletedAt=cmd.CompletedAt}
        _=db.Put(s.store.DB,"automation_execution_logs",id,v.HomeID,v)
    }
}
func (s *Server) automationDisableRemovedDevice(q *request,d model.Device){
    for _,r:=range list[automationRule](q.q,"automation_rules",&d.HomeID){
        used:=r.Trigger.DeviceID==d.ID
        for _,c:=range r.Conditions{used=used||c.DeviceID==d.ID}
        for _,a:=range r.Actions{used=used||a.DeviceID==d.ID}
        if used{r.Enabled=false;r.UpdatedAt=now();save(q.q,"automation_rules",r.ID,r.HomeID,r)}
    }
}
func (s *Server) automationRemoveHome(q *request,id string){
    check(db.DeleteChildren(q.q,"automation_rules",id))
    check(db.DeleteChildren(q.q,"automation_execution_logs",id))
}
func (s *Server) automationCleanup(t time.Time){
    _,e:=s.store.DB.Exec("DELETE FROM automation_execution_logs WHERE updated < ?",t.Add(-90*24*time.Hour).UnixMilli())
    if e!=nil{return}
}


// Statistics are computed from all retained log records, not from the
// paginated activity feed. Multi-action scenes count as one execution.
type automationDailyCount struct {
    Date string `json:"date"`
    Count int `json:"count"`
}
type automationStatistics struct {
    LastSevenDays int `json:"lastSevenDays"`
    PreviousSevenDays int `json:"previousSevenDays"`
    Today int `json:"today"`
    Successful int `json:"successful"`
    Daily []automationDailyCount `json:"daily"`
}
func summarizeAutomation(logs []automationLog,t time.Time,loc *time.Location)automationStatistics{
    local:=t.In(loc)
    today:=time.Date(local.Year(),local.Month(),local.Day(),0,0,0,0,loc)
    start:=today.AddDate(0,0,-13)
    after:=today.AddDate(0,0,1)
    type execution struct{time time.Time;success,failed,skipped,pending bool}
    grouped:=map[string]*execution{}
    for _,l:=range logs {
        if l.CreatedAt.Before(start)||!l.CreatedAt.Before(after){continue}
        id:=l.ExecutionID;if id==""{id=l.ID}
        e:=grouped[id]
        if e==nil{e=&execution{time:l.CreatedAt};grouped[id]=e}
        switch l.Status{
        case "SUCCESS":e.success=true
        case "FAILED","TIMEOUT":e.failed=true
        case "SKIPPED":e.skipped=true
        default:e.pending=true
        }
    }
    var result automationStatistics
    result.Daily=make([]automationDailyCount,7)
    for i:=0;i<7;i++{
        day:=today.AddDate(0,0,i-6)
        result.Daily[i]=automationDailyCount{Date:day.Format("2006-01-02")}
    }
    for _,e:=range grouped{
        day:=e.time.In(loc).Format("2006-01-02")
        if e.time.Before(today){
            // Date arithmetic respects local daylight-saving transitions.
            inWeek:=false
            for _,d:=range result.Daily[:6]{if d.Date==day{inWeek=true;break}}
            if !inWeek{result.PreviousSevenDays++;continue}
        }
        result.LastSevenDays++
        if day==result.Daily[6].Date{result.Today++}
        for i:=range result.Daily{if result.Daily[i].Date==day{result.Daily[i].Count++;break}}
        if e.success&&!e.failed&&!e.skipped&&!e.pending{result.Successful++}
    }
    return result
}
