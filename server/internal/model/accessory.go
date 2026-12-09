package model

import (
	"encoding/json"
	"math"
	"strings"
)

func (d Device) IsSoil() bool { return d.Type == "SMART_IRRIGATION" || d.Type == "" }

func (c Capability) Numeric() bool {
	switch strings.ToLower(c.Type) {
	case "integer", "number", "float", "double", "percentage": return true
	}
	return false
}

func (c Capability) Accepts(value json.RawMessage) bool {
	if len(value) == 0 || string(value) == "null" { return false }
	if strings.EqualFold(c.Type, "Boolean") {
		var v *bool
		return json.Unmarshal(value, &v) == nil && v != nil
	}
	if !c.Numeric() {
		var v *string
		return strings.EqualFold(c.Type, "String") && json.Unmarshal(value, &v) == nil && v != nil
	}
	var v *float64
	if json.Unmarshal(value, &v) != nil || v == nil || math.IsNaN(*v) || math.IsInf(*v, 0) { return false }
	n := *v
	if strings.EqualFold(c.Type, "Integer") && math.Trunc(n) != n { return false }
	if strings.EqualFold(c.Type, "Percentage") && (n < 0 || n > 100) { return false }
	if c.MinValue != nil && n < *c.MinValue || c.MaxValue != nil && n > *c.MaxValue { return false }
	return true
}

// Explicit profile policy; advertised writable metadata alone is insufficient.
func (d Device) CanSetProperty(c Capability, value json.RawMessage) bool {
	if d.IsSoil() || !c.Readable || !c.Writable || !c.Accepts(value) { return false }
	typ := strings.ToUpper(d.Type)
	switch c.Key {
	case "power":
		return strings.EqualFold(c.Type, "Boolean") && (typ == "LIGHT" || typ == "SWITCH" || typ == "OUTLET" || typ == "FAN")
	case "brightness", "fanSpeed":
		if !(c.Key == "brightness" && typ == "LIGHT" || c.Key == "fanSpeed" && typ == "FAN") { return false }
		if !c.Numeric() || c.MinValue == nil || c.MaxValue == nil || *c.MinValue < 0 || *c.MaxValue > 100 || *c.MinValue >= *c.MaxValue { return false }
		if c.Step == nil || *c.Step <= 0 || *c.Step > *c.MaxValue-*c.MinValue { return false }
		var n float64
		if json.Unmarshal(value, &n) != nil { return false }
		steps := (n-*c.MinValue)/ *c.Step
		return math.Abs(steps-math.Round(steps)) < 1e-7
	}
	return false
}
