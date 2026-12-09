# Smart Home protocol index

Common v1 contracts shared by server, iPhone and device implementations:

- [Cloud REST, identity, device management, WebSocket and command lifecycle](stage-3.md)
- [Wi-Fi provisioning, local HTTPS and LAN authentication](local-v1.md)

Device profiles define their own capabilities, state properties, metrics, configuration bounds, commands, hardware safety and transport constraints.

| Device type | Profile |
|---|---|
| SMART_IRRIGATION | [Smart Soil / ESP8266](../smart-soil/protocol/stage-3b.md) |

Add future profiles under `<device-directory>/protocol/`. Keep common routes, wire envelope and identity semantics in this directory. See [generic accessory profile](accessory-v1.md) for runtime device categories, capability-driven state, and supported property controls. Smart Soil retains its existing configuration and safety commands.
