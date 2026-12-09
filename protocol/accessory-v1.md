# Generic accessories (v1)

The existing identity, enrollment, QR, HTTPS and WebSocket flow is shared. Devices
register their own type and capabilities; the app does not invent hardware.
Existing SmartSoil- setup SSIDs remain valid; new devices use SmartHome- followed
by a unique suffix, with the existing certificate pin and port 8443.

| Type | Category | Writable properties |
|---|---|---|
| SMART_IRRIGATION | Plant care | Existing soil-specific commands/config |
| LIGHT | Lighting | power, brightness |
| SWITCH, OUTLET | Switches and outlets | power |
| FAN | Climate | power, fanSpeed |
| SENSOR, TEMPERATURE_SENSOR, HUMIDITY_SENSOR, MOTION_SENSOR, CONTACT_SENSOR | Sensors | None |
| THERMOSTAT, AIR_CONDITIONER, HUMIDIFIER, AIR_PURIFIER | Climate | None yet |
| LOCK, CAMERA, ALARM | Security | None yet |
| Other types | Other | None |

Example registration capabilities for a light:

```json
[
  {"key":"power","type":"Boolean","readable":true,"writable":true},
  {"key":"brightness","type":"Percentage","readable":true,"writable":true,"unit":"%","minValue":0,"maxValue":100,"step":5}
]
```

STATE_REPORT / HELLO state properties use the same keys, e.g.
`{"power":true,"brightness":65}`. Common state envelope still applies; set
configVersion to 0 if no profile configuration exists. Non-soil devices do not
use the soil config endpoint or CONFIG_REPORT. Generic readable scalar types are
Boolean, String, Integer, Number, Float, Double and Percentage; null or absent
means unknown. Numeric readable properties are sampled once per minute per
device and key; GET history with metric returns that series.

POST /devices/{id}/commands:

```json
{"commandId":"unique-id","action":"SET_PROPERTY","params":{"key":"brightness","value":70}}
```

Only the explicit controls in the table are supported. Numeric control requires
declared bounds in 0–100 and a positive step; values must lie on that step grid.
The device must independently validate and apply the command, return
COMMAND_ACK / COMMAND_RESULT and publish a newer STATE_REPORT. App controls
send absolute values via the server, do not replay, and show confirmation
only after an observed matching state. Unknown/read-only capabilities are not
automatically writable. Do not implement generic commands for locks, heating,
pumps or other safety-critical actuators without their dedicated profile.

This is a custom Smart Home protocol, not Apple HomeKit or Matter. Actual new
hardware needs matching firmware, identity enrollment and device-side tests.
