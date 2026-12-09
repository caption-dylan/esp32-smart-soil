# Home Studio 1.0 — stage 4B

Approved stage 2 design, iOS/iPadOS 17+. SwiftUI native TabView on compact/iPhone, native NavigationSplitView on regular iPad. Home/Devices/Settings are stable destinations; Settings, full detail and pairing are explicit placeholders until their approved subphases. Normal launches use only a configured real service; unconfigured launches show an empty configuration entry. MockRepository is reserved for automated tests. Room groups, summary counts, loading/empty/failure, pull refresh, device status, capability-driven quick watering and Care Range. Manual start confirms a bounded duration (default 5 seconds, limited by applied config); stop is separate; command receipt is not used as pump state. Uncertain writes never replay automatically. Foreground read-only device state polling every two seconds (one second while watering or a command is pending); no background control commands. Water animation follows confirmed live pump state and respects Reduce Motion. Full WSS lifecycle is pending.

## Design tokens and HIG

Use pinned .design-rules/SKILL.md and relevant references (commit f3379aca87f2c25ce934a121aefc7c1d2e8b0cdb).
Read accessibility, layout, typography, color, designing-for-ios, designing-for-ipados, tab-bars, sidebars, split-views, collections, buttons, liquid-glass, dark-mode, motion.

| Role | Light | Dark |
|---|---|---|
| Background | #EDEFE9 | #121713 |
| Card | #FFFFFF | #202822 |
| Primary | #19251F | #F0F4EF |
| Secondary | #55615A | #ACB9AF |
| Accent | #27634D | #93CFAB |
| Warning | #87541C | #E7BC80 |
| Danger | #A32C32 | #F6A0A3 |

Computed WCAG foreground contrast against background/card respectively: light primary 13.67/15.84, secondary 5.59/6.47, accent 6.09/7.05, warning 5.47/6.33, danger 6.12/7.09; dark primary 16.32/13.61, secondary 8.91/7.43, accent 10.15/8.47, warning 10.28/8.58, danger 9.05/7.55. Solid content cards (18pt corner), native controls/navigation, no custom stacked glass. System chrome adopts native appearance when built/run with supporting SDK/OS; do not simulate Liquid Glass on older systems.

- Layout / Adaptability, Split views / Tablet: native adaptive columns, compact fallback and one column at accessibility Dynamic Type sizes.
- Accessibility / Vision and Mobility, Typography: SF system styles, scalable text, state conveyed by text and icon, accessibility labels and values, 44pt custom action regions.
- Color / Best practices, Dark Mode / Dark Mode colors: semantic light/dark palettes, increased contrast fallback, no forced appearance. Solid content surfaces do not depend on transparency.
- Buttons / Best practices: press feedback and separate card navigation versus quick action. Native confirmation for start.
- Motion / Best practices: brief marker/press animation, disabled with Reduce Motion.
- Collections / Best practices: standard adaptive grid; only nonempty room groups.
- Liquid Glass / The two layers: system navigation/control materials only; no glass content cards.

## Manual visual QA (not yet verified)

iPhone portrait and landscape, iPad landscape/portrait and narrow multitasking. Test standard and largest accessibility Dynamic Type, VoiceOver focus order and labels, Increase Contrast, Reduce Motion, Reduce Transparency, dark/light. Verify navigation from both tabs, sidebar selection, confirmation, state readback, offline/error disabled actions, empty state and retry. No camera/local network permission at startup. Build success does not prove rendered appearance or accessibility.

The stage 3B LAN config/history and physical verification gaps are unchanged. Stage 4C only after explicit approval. See docs/DEV_HANDOFF.md.
