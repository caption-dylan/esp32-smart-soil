package model

import "testing"

func TestWateringScheduleValidation(t *testing.T) {
    s:=DefaultWateringSchedule()
    if !s.Valid(){t.Fatal("default windows invalid")}
    if !s.Enabled || s.MorningStartMinute!=360 || s.MorningEndMinute!=600 ||
        s.EveningStartMinute!=1020 || s.EveningEndMinute!=1260 {
        t.Fatal("incorrect midday-safe defaults",s)
    }
    invalid:=s;invalid.UTCOffsetMinutes=841
    if invalid.Valid(){t.Fatal("UTC offset outside range")}
    invalid=s;invalid.EveningStartMinute=-1
    if invalid.Valid(){t.Fatal("negative time accepted")}
    invalid=s;invalid.MorningEndMinute=invalid.MorningStartMinute
    if invalid.Valid(){t.Fatal("empty time window accepted")}
    s.MorningStartMinute=23*60;s.MorningEndMinute=2*60
    if !s.Valid(){t.Fatal("cross-midnight schedule should be supported")}
    c:=DefaultConfig("soil")
    if c.WateringSchedule==nil || !c.WateringSchedule.Valid(){t.Fatal("schedule must default on")}
}
