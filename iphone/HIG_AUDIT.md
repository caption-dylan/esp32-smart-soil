# Smart Home Studio 1.0 — Stage 5 HIG audit

## Summary

Overall source-level rating: Good after fixes, with rendered and physical-device acceptance still outstanding. The product's visual thesis is a quiet native home utility with one memorable element: Care Range, a shared moisture/automation threshold ruler. Keep the approved green palette, solid content, rounded system display numerals and native navigation; do not introduce decorative glass, gradient or extra brand marks. This is a source audit, not a claim of a visual or accessibility certification.

Baseline: PR #9 head 11536baf97ee509ee3868a65a06dade714e141b9. Latest 4F PR CI 48202688204 passed; source CI 48202377153 logs confirm 30 tests, zero failures and simulator build.

## References actually fetched

Pinned .design-rules upstream dickwu/apple-design-skill at f3379aca87f2c25ce934a121aefc7c1d2e8b0cdb: SKILL.md, references/code-audit.md, references/hig/{accessibility,layout,typography,color,designing-for-ios,designing-for-ipados,voiceover,motion,dark-mode,liquid-glass,split-views,tab-bars,buttons,feedback,alerts,text-fields,settings,charts,onboarding,privacy,writing,sheets,toolbars,loading,modality,entering-data,designing-for-iphone-duo,icons,materials}.md. Review through the five lenses in the prescribed order. File/heading below refers to these local skill references.

## 1. Accessibility

| Severity | What | Why | Fix |
|---|---|---|---|
| Critical | Device cards contain nested meaningful visual values in a single navigation button; spoken order and stale values can be ambiguous. | voiceover.md / Descriptions: provide descriptive labels for key elements; accessibility.md / Vision: don't rely on color. | HomeDeviceCardView explicitly labels name, status, moisture, thresholds, pump and automation via shared accessibilitySummary. Separate watering control kept. Unknown readings and stale automation clearly distinguished. |
| Critical | Device detail could say pump is running/closed when only old or offline readings exist. | accessibility.md / Vision; feedback.md / Best practices: important status must be perceivable and accurate. | Shared pumpStatusText reports unknown unless live; detail marks stale data, no optimistic physical state. Regression test offline, stale expiry and fresh reload. |
| High | Segmented history picker and welcome action row can become crowded at accessibility text sizes. Fixed chart height can crowd labels. | typography.md / Supporting Dynamic Type; charts.md / Enhancing the accessibility of a chart. | Inline history picker at accessibility sizes, scaled chart height capped at 360pt, recent numeric rows combined, explicit chart hint. Welcome actions stack at accessibility sizes. |
| High | Calibration, Wi-Fi, device name and URL inputs previously relied on placeholder names that disappear. | text-fields.md / Best practices: use a separate label to identify purpose; entering-data.md / Best practices. | Persistent visible labels across configuration, setup and settings, with specific LAN input accessibility labels. |
| Medium | Error banner used a material without explicit reduced-transparency alternative. | accessibility.md / Vision; materials.md / Standard materials. | Use opaque system background when Reduce Transparency is enabled. Native materials otherwise; existing Reduce Motion-aware animations retained. |

Measured sRGB token contrast using WCAG relative luminance, minimum across primary/secondary/accent/warning/danger text against background and solid surface: light 5.47:1, dark 7.43:1. New gauge track vs surface 3.47:1 light and 3.83:1 dark. Increased contrast uses primary/secondary track/border. These are source token calculations, not rendered controls or disabled-state measurements.

## 2. Platform

| Severity | What | Why | Fix |
|---|---|---|---|
| High | Transition between iPad regular three-column and compact tab/navigation layout could discard selected device or settings category. | split-views.md / Best practices: persistently highlight current selection; layout.md / Adaptability. | Transfer active section selection between regular selection and compact paths on size transition; clear pending watering selection when home changes. Sidebar navigation rows have 44pt minimum. |
| Medium | Add-device toolbar available with no selected home or during management. | toolbars.md / Actions; buttons.md / Best practices: clear available actions. | Disable until a home is selected and no management is underway; existing create-home empty state remains. |
| Medium | Native modal flow can be exited while suspend cleanup is still running. | sheets.md / Best practices; modality.md / Best practices: clear completion and exit. | Explicit suspend result and busy lock before dismiss; setup stays single scoped modal with existing cancel/retain paths. |
| Retain | Native TabView, NavigationStack, NavigationSplitView, native Form and system permission dialogs. | designing-for-ios.md / Best practices; designing-for-ipados.md / Best practices; tab-bars.md / Best practices; liquid-glass.md / The two layers. | No custom tab bar/forced global layout, no decorative glass on content, appearance follows system. Minimum iOS/iPadOS 17 retained. |

## 3. Craft

| Severity | What | Why | Fix |
|---|---|---|---|
| High | Care Range marker center used inset width while threshold positions used entire width, causing a mismatch near endpoints. Track had low visual contrast. | layout.md / Visual hierarchy; color.md / Inclusive color; charts.md / Axes. | One shared inset track geometry for marker center and threshold edges, unique edge identity, dedicated higher-contrast track token. Preserve native text and shape/labels; no purely color-dependent threshold. |
| Medium | Numeric/threshold accessibility labels could use different precision from visible text. | typography.md / Ensuring legibility; voiceover.md / Descriptions. | Use localized decimal precision for spoken gauge thresholds and values. |
| Retain | Green palette, one signature gauge, quiet solid cards, SF Symbols and native forms. | SKILL.md / Lens 3; icons.md / Best practices; dark-mode.md / Best practices. | Preserve product identity, no additional decorative component. |

## 4. Interaction

| Severity | What | Why | Fix |
|---|---|---|---|
| High | A home confirmation derived duration dynamically from latest config, so the confirmation's target could change before tap. | alerts.md / Content; feedback.md / Best practices. | Capture device ID, name and seconds when opening dialog. Detail also captures confirmed duration. Existing current model guards still revalidate before any command; no replay. |
| High | Live mode refreshed only on foreground/manual action; time-based isLive could expire without an observed state update. | feedback.md / Best practices: status near content; loading.md / Best practices. | Foreground task keyed to explicit service start and phase. A 5-second local clock-only invalidation turns expired readings into cached state, no network polling. Demo retains existing local refresh. No WSS implementation claim. |
| High | Create-home path had no management lock and treated transport failure as refresh failure, which could allow repeated submission. | entering-data.md / Best practices; feedback.md / Best practices. | Serialize creation, trim and validate name, distinguish saved/conflict/invalid/uncertain, reload once and show inline feedback. No automatic retry. |
| Medium | Optional LAN validation success could remain visible when user changed address. Setup exit lacked serialized cleanup; partial QR text remained in UI background. | feedback.md / Best practices; privacy.md / Protecting data. | Track exact verified host, clear prior success before new verification, show success only for matching draft; serialize suspend; clear QR/password on background. |
| Medium | Settings LAN input could change during in-flight address validation; generic error asserted invalid address not saved even when result unknown. | feedback.md / Best practices; entering-data.md / Best practices. | Lock address/device fields while diagnosing and use uncertainty copy. Existing destructive confirmations and no-replay rules retained. |

## 5. Copy

| Severity | What | Why | Fix |
|---|---|---|---|
| Medium | "开发服务" is outdated now that release supports user-configured service. "Bonjour" is implementation jargon. | writing.md / Best practices. | Use "远端服务" and "局域网浏览可用"; explain direct connection without promising discovered devices. |
| Medium | Demo suspend claimed recoverability despite in-memory-only service. Gauge said "当前湿度" even when stale. | writing.md / Best practices; feedback.md / Best practices. | Demo exit explicitly states progress is not saved; gauge speaks neutral "湿度读数"; card/detail distinguish current vs previous data. |
| Medium | Completion progress said finishing rather than optional LAN test. Command confirmation copy could imply physical state. | writing.md / Best practices. | "正在验证局域网地址" and explicit device-reported state wording. |

## Coverage and platform limits

Reviewed active source screens: HomeStudioRoot and HomeOverview, HomeDeviceCardView, CareRangeView, DeviceStudioView (watering/automation/history/calibration/diagnostics), DeviceConfigEditor, SetupStudioView (all six steps and completion, scanner/manual input, exit/exception/recovery), PairingQRScanner, WelcomeGuideCard/WelcomePermissionView, SettingsMenu/SettingsDetail (all seven categories plus editors/delete confirmation), SmartHomeApp invalid-server banner; also reviewed old FoundationView (unreachable stage-4A diagnostic shell, retained without exposure). Checked associated model/repository state guards, existing theme, permission adapters and workflows. The review does not include actual iPhone Duo hardware; resize behavior only source-level. No app-specific appearance toggle added.

## Verification

Stage 5 final source checkpoint c46749e708bca6e60e8da63b5dd462acd924f66b. Added HIGAuditTests.swift (3 tests; cumulative 33 passed, zero failures). iOS CI now compiles Debug and Release generic iOS Simulator for iPhone/iPad. Stage 5 runs: iOS https://github.com/caption-dylan/esp32-smart-soil/actions/runs/48204036826; Go https://github.com/caption-dylan/esp32-smart-soil/actions/runs/48203961646; firmware https://github.com/caption-dylan/esp32-smart-soil/actions/runs/48203970637 (host safety/RFC8032, debug and release passed). Verified logs: iOS job 147963283851 completed success, 33 tests zero failures, both Debug and Release BUILD SUCCEEDED; Go job 147963039465 completed success, go test -race, go vet and Linux build. Firmware jobs 147963067517/147963067564/147963067656 all completed success. Subsequent changes are documentation only; latest PR-specific checks may be pending and must be checked separately. Only informational AppIntents metadata warning in iOS. Go and firmware sources unchanged, workflow triggers expanded.

No interactive simulator, screenshots, actual VoiceOver, Accessibility Inspector, max Dynamic Type, Reduce Motion/Transparency, dark/light/increased contrast rendering, iPad window/multitasking/rotation or real OS permission checks were executed. Those are mandatory before full HIG acceptance. No signed device builds, ESP8266 physical pump operation or real TLS/SoftAP integration performed. Keep 3B physical disconnected-pump safety gates, offline config/history reconciliation, automatic Bonjour endpoint resolution, WSS reconnection, identity recovery and production enrollment gaps in handoff. Do not merge or move to a new implementation phase without approval.
