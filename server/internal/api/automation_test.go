package api

import (
    "encoding/json"
    "testing"
    "time"

    "github.com/caption-dylan/esp32-smart-soil/server/internal/model"
    db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

func newAutomationTest(t *testing.T)(*testAPI,string,string){
    t.Helper()
    a:=fixture(t)
    token:=str(a.login("automation-owner"),"accessToken")
    home:=str(a.call("POST",prefix+"/homes",token,map[string]string{"name":"测试家庭"},201),"id")
    return a,token,home
}
func notifyRule(name string,trigger map[string]any)map[string]any{
    return map[string]any{
        "name":name,"enabled":true,"trigger":trigger,
        "actions":[]map[string]any{{"type":"NOTIFY","message":"自动化通知"}},
        "conditions":[]any{},"maxPerDay":3,"cooldownSeconds":60,"timezone":"UTC",
    }
}
func TestAutomationCRUDAndOwnership(t *testing.T){
    a,token,home:=newAutomationTest(t)
    other:=str(a.login("outside-owner"),"accessToken")
    base:=prefix+"/homes/"+home+"/automations"
    rule:=notifyRule("早上提醒",map[string]any{"type":"MANUAL"})
    a.call("POST",base,other,rule,403)
    a.call("POST",base,token,notifyRule("错误规则",map[string]any{"type":"TIME","at":"26:80"}),400)
    created:=a.call("POST",base,token,rule,201)
    id:=str(created,"id")
    if created["name"]!="早上提醒"{t.Fatal(created)}
    if items:=a.call("GET",base,token,nil,200)["items"].([]any);len(items)!=1{t.Fatal(items)}
    a.call("PATCH",prefix+"/automations/"+id,other,map[string]any{"enabled":false},403)
    a.call("PATCH",prefix+"/automations/"+id,token,map[string]any{"name":"修改后","enabled":true},200)
    executed:=a.call("POST",prefix+"/automations/"+id+"/execute",token,nil,202)
    items:=executed["items"].([]any)
    if len(items)!=1||items[0].(map[string]any)["status"]!="SUCCESS"{t.Fatal(executed)}
    log:=a.call("GET",prefix+"/homes/"+home+"/automation-logs",token,nil,200)
    if len(log["items"].([]any))!=1{t.Fatal(log)}
    a.call("GET",prefix+"/homes/"+home+"/automation-logs",other,nil,403)
    // Cooldown is enforced on the server, independently of client UI.
    again:=a.call("POST",prefix+"/automations/"+id+"/execute",token,nil,202)
    if again["items"].([]any)[0].(map[string]any)["status"]!="SKIPPED"{t.Fatal(again)}
    a.call("DELETE",prefix+"/automations/"+id,other,nil,403)
    a.call("DELETE",prefix+"/automations/"+id,token,nil,200)
    a.call("POST",prefix+"/automations/"+id+"/execute",token,nil,404)
    a.call("DELETE",prefix+"/homes/"+home,token,nil,200)
}
func TestAutomationScheduleAndExternalEvent(t *testing.T){
    a,token,home:=newAutomationTest(t)
    at:=time.Now().UTC().Add(2*time.Minute).Truncate(time.Minute)
    rule:=notifyRule("定时提醒",map[string]any{"type":"TIME","at":at.Format("15:04")})
    a.call("POST",prefix+"/homes/"+home+"/automations",token,rule,201)
    base:=prefix+"/homes/"+home
    a.s.mu.Lock()
    a.s.automationTick(at)
    a.s.automationTick(at.Add(5*time.Second))
    a.s.mu.Unlock()
    logs:=a.call("GET",base+"/automation-logs",token,nil,200)["items"].([]any)
    if len(logs)!=1{t.Fatalf("same-minute schedule should fire once: %d",len(logs))}
    eventRule:=notifyRule("下雨",map[string]any{"type":"EVENT","event":"weather.rain"})
    a.call("POST",base+"/automations",token,eventRule,201)
    if matched:=a.call("POST",base+"/automation-events",token,map[string]string{"event":"weather.rain"},202)["matched"];matched!=float64(1){t.Fatal(matched)}
    if matched:=a.call("POST",base+"/automation-events",token,map[string]string{"event":"weather.clear"},202)["matched"];matched!=float64(0){t.Fatal(matched)}
    if len(a.call("GET",base+"/automation-logs",token,nil,200)["items"].([]any))!=2{t.Fatal("external event not logged")}
}
func TestAutomationStateEdgeAndUnsafePump(t *testing.T){
    a,token,home:=newAutomationTest(t)
    device:=model.Device{ID:"soil-automation",HomeID:home,Name:"阳台土壤",Type:"SMART_IRRIGATION",
        Capabilities:[]model.Capability{{Key:"pump",Writable:true}}}
    a.s.mu.Lock()
    if e:=db.Put(a.s.store.DB,"devices",device.ID,home,device);e!=nil{t.Fatal(e)}
    if e:=db.Put(a.s.store.DB,"device_configs",device.ID,device.ID,model.DefaultConfig(device.ID));e!=nil{t.Fatal(e)}
    a.s.mu.Unlock()
    trigger:=map[string]any{"type":"STATE","deviceId":device.ID,"key":"soilMoisture","op":"<=","value":25}
    rule:=notifyRule("缺水提醒",trigger)
    a.call("POST",prefix+"/homes/"+home+"/automations",token,rule,201)
    before:=model.DeviceState{DeviceID:device.ID,Online:true,Properties:json.RawMessage(`{"soilMoisture":50}`)}
    after:=model.DeviceState{DeviceID:device.ID,Online:true,Properties:json.RawMessage(`{"soilMoisture":20}`)}
    a.s.mu.Lock()
    a.s.automationOnState(device.ID,before,after,now())
    a.s.automationOnState(device.ID,after,after,now())
    a.s.mu.Unlock()
    records:=a.call("GET",prefix+"/homes/"+home+"/automation-logs",token,nil,200)["items"].([]any)
    if len(records)!=1{t.Fatalf("edge must fire only once: %d",len(records))}
    pump:=notifyRule("水泵安全",map[string]any{"type":"MANUAL"})
    pump["actions"]=[]map[string]any{{"type":"SET_PUMP","deviceId":device.ID,
        "params":map[string]any{"enabled":true,"durationSeconds":5}}}
    result:=a.call("POST",prefix+"/homes/"+home+"/automations",token,pump,201)
    if result["cooldownSeconds"]!=float64(60)||result["maxPerDay"]!=float64(3){t.Fatal("missing pump safety limits")}
    response:=a.call("POST",prefix+"/automations/"+str(result,"id")+"/execute",token,nil,202)
    logs:=response["items"].([]any)
    if len(logs)!=1||logs[0].(map[string]any)["reason"]!="DEVICE_OFFLINE"{t.Fatal(response)}
}

func TestAutomationCommandResultUpdatesExecutionLog(t *testing.T) {
    a,_,home:=newAutomationTest(t)
    stamp:=now()
    record:=automationLog{ID:"automation-log",HomeID:home,RuleID:"r1",RuleName:"测试",ExecutionID:"e1",
        CommandID:"device-command-1",Action:"SET_PUMP",Status:"SENT",CreatedAt:stamp}
    a.s.mu.Lock()
    if e:=db.Put(a.s.store.DB,"automation_execution_logs",record.ID,home,record);e!=nil{t.Fatal(e)}
    result:=model.Command{ID:"device-command-1",Status:"SUCCESS",CompletedAt:&stamp}
    a.s.automationCommandUpdated(result)
    updated,e:=db.Get[automationLog](a.s.store.DB,"automation_execution_logs",record.ID)
    a.s.mu.Unlock()
    if e!=nil||updated.Status!="SUCCESS"||updated.CompletedAt==nil{t.Fatalf("result not reconciled: %+v %v",updated,e)}
}

func TestAutomationStatisticsRealExecutionsAndTimezone(t *testing.T) {
    loc,e:=time.LoadLocation("Asia/Singapore")
    if e!=nil{t.Fatal(e)}
    ref:=time.Date(2026,12,10,3,0,0,0,time.UTC) // 11:00 Singapore
    logs:=[]automationLog{
        {ID:"1",ExecutionID:"same-scene",CreatedAt:ref,Status:"SUCCESS"},
        {ID:"2",ExecutionID:"same-scene",CreatedAt:ref,Status:"SUCCESS"},
        {ID:"3",ExecutionID:"previous-day",CreatedAt:ref.Add(-24*time.Hour),Status:"SUCCESS"},
        {ID:"4",ExecutionID:"skipped-today",CreatedAt:ref,Status:"SKIPPED"},
        {ID:"5",ExecutionID:"last-week",CreatedAt:ref.Add(-8*24*time.Hour),Status:"SUCCESS"},
        {ID:"6",ExecutionID:"too-old",CreatedAt:ref.Add(-15*24*time.Hour),Status:"SUCCESS"},
    }
    got:=summarizeAutomation(logs,ref,loc)
    if got.LastSevenDays!=3||got.PreviousSevenDays!=1||got.Today!=2||got.Successful!=2{
        t.Fatalf("unexpected seven day figures: %+v",got)
    }
    if len(got.Daily)!=7||got.Daily[6].Date!="2026-12-10"||got.Daily[6].Count!=2||got.Daily[5].Count!=1{
        t.Fatalf("unexpected daily buckets: %+v",got.Daily)
    }
    a,token,home:=newAutomationTest(t)
    other:=str(a.login("other-stats-owner"),"accessToken")
    url:=prefix+"/homes/"+home+"/automation-statistics?timezone=Asia%2FSingapore"
    a.call("GET",url,other,nil,403)
    a.call("GET",url,token,nil,200)
    a.call("GET",prefix+"/homes/"+home+"/automation-statistics?timezone=Not_A_Zone",token,nil,400)
}
