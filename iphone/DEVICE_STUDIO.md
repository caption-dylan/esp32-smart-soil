# Device Studio 1.0 — stage 4C

iOS/iPadOS 17+. Reuses Home Studio palette, Care Range and observable HomeStudioModel. Both compact tab navigation stacks and regular iPad detail pane route to DeviceStudioView; no separate device state cache or network requests in Views. iPad panel layout depends on available width and Dynamic Type, not device model. App remains explicitly mock-only.

## Detail and interactions

- Header: device name, status label/icon, source and observation time. Moisture panel uses the original Care Range and marks stale values. Missing readings show unknown, not zero.
- Manual watering: stepper, bounded duration (1–30s and applied device maximum), confirmation; separate stop. Uses the same action guard and state readback as Home. No optimistic physical state or automatic retry.
- Automation: applied configuration summary, native sheet with toggle, threshold and hysteresis sliders and max duration stepper. Save explicitly, using expectedVersion and unique commandId. Calibration: measured dry/wet ADC fields, require 0–1023 and dry minus wet >=20; cannot enable uncalibrated automatic mode. Save may stop pump; no remote factory reset. Device-specific controls gated on advertised capabilities.
- Configuration receipt is not proof of application. Pending version and command ID shared with Home; explicit read-only reconciliation, no replay. Failed/uncertain writes keep start/edit blocked until a fresh observation after a conservative 90s interval. A desired/applied mismatch disables pump start. Offline configuration writes remain unsupported.
- History: native Swift Charts, 24h/7d range, fixed 0–100 percent axis, loading/empty/retry, recent numeric disclosure and accessible chart labels. Repository fetch paginated, bounded to 64 pages, checks device/metric/range and deduplicates IDs. Studio MockRepository generates clearly labeled synthetic sample history; normal mock fixture stays empty. Only cloud moisture history is implemented on Go, not local history sync.
- Diagnostics: firmware/model/protocol, Wi-Fi signal, uptime, version, sensor error and refresh. No sensitive tokens. Real WSS reconnection and firmware validation remain later gates.

## Design references

Read pinned .design-rules SKILL.md and HIG accessibility, layout, typography, color, designing-for-ios, designing-for-ipados, toggles, sliders, charts, buttons, alerts, dark-mode, motion, feedback, liquid-glass. Use original solid cards, no new gradient/shadow/glass styling. Existing palette contrast minimum 5.47:1 light and 7.43:1 dark for original text pairs. Layout / Adaptability: stacked controls in narrow widths and accessibility sizes. Toggles / Best practices: explicit draft and applied state. Sliders / Best practices: visible values and direction. Charts / Marks: native line and point marks, labeled axes and numeric alternative. Feedback / Best practices: local status text; Buttons / Best practices: 44pt targets. Alerts / Best practices: only explicit start confirmation. Motion / Best practices: inherited Reduce Motion-aware Care Range, native controls. Liquid Glass / The two layers: system navigation/control appearance only, solid content surfaces.

## Verification

Source-level only until CI completes. Four additional XCTest cases: bounds/calibration, versioned save and shared state, offline restriction, history range/empty. Verify package tests and simulator build. Manual actual iPhone/iPad layout, dark mode, large Dynamic Type, VoiceOver, Reduce Motion/Transparency, keyboard and multitasking not verified yet. Hardware and actual cloud/local interoperability remain outstanding. Do not proceed to stage 4D without user confirmation.
