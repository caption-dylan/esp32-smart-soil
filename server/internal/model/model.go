package model

import (
	"encoding/json"
	"time"
)

type Installation struct {
	ID string `json:"id"`
	PublicKey string `json:"publicKey"`
	Challenge string `json:"challenge"`
	ChallengeID string `json:"challengeId"`
	ExpiresAt time.Time `json:"expiresAt"`
}

type Session struct {
	ID string `json:"id"`
	InstallationID string `json:"installationId"`
	AccessHash string `json:"accessHash"`
	RefreshHash string `json:"refreshHash"`
	AccessExpires time.Time `json:"accessExpires"`
	RefreshExpires time.Time `json:"refreshExpires"`
}

type Home struct {
	ID string `json:"id"`
	Name string `json:"name"`
	OwnerID string `json:"ownerId"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

type Room struct {
	ID string `json:"id"`
	HomeID string `json:"homeId"`
	Name string `json:"name"`
	Icon string `json:"icon"`
	SortOrder int64 `json:"sortOrder"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

type Capability struct {
	Key string `json:"key"`
	Type string `json:"type"`
	Readable bool `json:"readable"`
	Writable bool `json:"writable"`
	Unit *string `json:"unit"`
	MinValue *float64 `json:"minValue"`
	MaxValue *float64 `json:"maxValue"`
	Step *float64 `json:"step"`
}

type Device struct {
	ID string `json:"id"`
	HardwareID string `json:"hardwareId"`
	HomeID string `json:"homeId"`
	RoomID *string `json:"roomId"`
	Name string `json:"name"`
	Type string `json:"type"`
	Model string `json:"model"`
	FirmwareVersion string `json:"firmwareVersion"`
	ProtocolVersion int64 `json:"protocolVersion"`
	Capabilities []Capability `json:"capabilities"`
	SortOrder int64 `json:"sortOrder"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

type DeviceCredential struct {
	DeviceID string `json:"deviceId"`
	TokenHash string `json:"tokenHash"`
}

type DeviceState struct {
	DeviceID string `json:"deviceId"`
	Online bool `json:"online"`
	BootID string `json:"bootId"`
	Sequence int64 `json:"sequence"`
	ConfigVersion int64 `json:"configVersion"`
	WifiRSSI *int64 `json:"wifiRssi"`
	UptimeSeconds int64 `json:"uptimeSeconds"`
	ErrorCode *string `json:"errorCode"`
	ReportedAt *time.Time `json:"reportedAt"`
	ReceivedAt time.Time `json:"receivedAt"`
	Properties json.RawMessage `json:"properties"`
}

type DeviceConfig struct {
	DeviceID string `json:"deviceId"`
	AutoMode bool `json:"autoMode"`
	MoistureThreshold float64 `json:"moistureThreshold"`
	MoistureHysteresis float64 `json:"moistureHysteresis"`
	MaxPumpDurationSeconds int64 `json:"maxPumpDurationSeconds"`
	PumpCooldownSeconds int64 `json:"pumpCooldownSeconds"`
	ReportIntervalSeconds int64 `json:"reportIntervalSeconds"`
	DryRaw *int64 `json:"dryRaw"`
	WetRaw *int64 `json:"wetRaw"`
	Version int64 `json:"version"`
	UpdatedAt time.Time `json:"updatedAt"`
}

type Command struct {
	ID string `json:"id"`
	DeviceID string `json:"deviceId"`
	Action string `json:"action"`
	Params json.RawMessage `json:"params"`
	Source string `json:"source"`
	Status string `json:"status"`
	IssuedBy string `json:"issuedBy"`
	CreatedAt time.Time `json:"createdAt"`
	ExpiresAt time.Time `json:"expiresAt"`
	AcknowledgedAt *time.Time `json:"acknowledgedAt"`
	CompletedAt *time.Time `json:"completedAt"`
	ErrorCode *string `json:"errorCode"`
}

type ProvisioningSession struct {
	ID string `json:"id"`
	HardwareID string `json:"hardwareId"`
	HomeID string `json:"homeId"`
	RoomID *string `json:"roomId"`
	DeviceID *string `json:"deviceId"`
	Status string `json:"status"`
	ErrorCode *string `json:"errorCode"`
	CreatedAt time.Time `json:"createdAt"`
	ExpiresAt time.Time `json:"expiresAt"`
	CompletedAt *time.Time `json:"completedAt"`
	ClaimHash string `json:"-"`
}

type History struct {
	ID string `json:"id"`
	DeviceID string `json:"deviceId"`
	Metric string `json:"metric"`
	Value float64 `json:"value"`
	RecordedAt time.Time `json:"recordedAt"`
}

type Message struct {
	Type string `json:"type"`
	MessageID string `json:"messageId"`
	DeviceID string `json:"deviceId"`
	Timestamp time.Time `json:"timestamp"`
	Payload json.RawMessage `json:"payload"`
}

type Enrollment struct {
	HardwareID string `json:"hardwareId"`
	DeviceSecret string `json:"deviceSecret"`
	OwnershipHash string `json:"ownershipHash"`
}

func DefaultConfig(id string) DeviceConfig {
	dry,wet:=int64(712),int64(294)
	return DeviceConfig{DeviceID:id, AutoMode:false, MoistureThreshold:50.7, MoistureHysteresis:0, MaxPumpDurationSeconds:10, PumpCooldownSeconds:60, ReportIntervalSeconds:5, DryRaw:&dry, WetRaw:&wet, Version:1, UpdatedAt:time.Now().UTC()}
}
