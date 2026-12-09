package model

import (
	"encoding/json"
	"testing"
)

func TestAccessoryPropertyPolicy(t *testing.T) {
	min, max, step := 0.0, 100.0, 5.0
	power := Capability{Key:"power", Type:"Boolean", Readable:true, Writable:true}
	level := Capability{Key:"brightness", Type:"Percentage", Readable:true, Writable:true, MinValue:&min, MaxValue:&max, Step:&step}
	light := Device{Type:"LIGHT"}
	for _,tc := range []struct{d Device; c Capability; v string; want bool}{
		{light,power,"true",true}, {light,power,"null",false}, {light,power,"\"true\"",false},
		{light,level,"65",true}, {light,level,"66",false}, {light,level,"105",false},
		{Device{Type:"LOCK"},power,"true",false}, {Device{Type:"SMART_IRRIGATION"},power,"true",false},
		{Device{Type:"FAN"},level,"65",false},
	} {
		if got:=tc.d.CanSetProperty(tc.c,json.RawMessage(tc.v));got!=tc.want{t.Errorf("%s %s %s got %t",tc.d.Type,tc.c.Key,tc.v,got)}
	}
}
