# Smart Home — Stage 4A

iOS/iPadOS 17+ foundation. Stage 2 Smart Home Studio 1.0 remains the approved visual design. The app launches Home Studio 1.0 with MockRepository(studio: true); no real commands or permission requests on launch. Stage 4B replaces the shell with Home Studio 1.0, an adaptive mock-only Home/Devices overview. See HOME_STUDIO.md, DEVICE_STUDIO.md and SETUP_STUDIO.md for stages 4B–4D.

## Build on Mac

    cd iphone
    brew install xcodegen
    xcodegen generate
    open SmartHome.xcodeproj

Choose an iPhone or iPad simulator in Xcode. For physical device use a personal signing team and unique bundle identifier. No push entitlement, hotspot entitlement or traditional sign-in is required by this stage. Project is generated from project.yml (not checked-in pbxproj). Swift package contains the core, no third-party runtime dependencies.

    swift test
    xcodebuild -project SmartHome.xcodeproj -scheme SmartHome -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

## Install on a physical iPhone or iPad

Requires macOS, full Xcode 15+ with the appropriate device OS support, XcodeGen and Python 3. In Xcode Settings > Accounts, add your Apple ID and ensure the signing team has an Apple Development certificate. Connect and unlock the device, trust the Mac and enable Developer Mode when required.

From the repository root:

```bash
bash iphone/install.sh
# Explicit Personal Team-compatible mode (also the default):
bash iphone/install.sh -P
# List eligible physical devices:
bash iphone/install.sh --list
# Choose a device and signing team:
bash iphone/install.sh -P --team ABCDE12345 --device 'YOUR_DEVICE_UDID'
# Release build; install but do not launch:
bash iphone/install.sh -P --release --no-launch
```

The installer regenerates SmartHome.xcodeproj using XcodeGen, selects exactly one eligible physical destination, builds with Xcode automatic development signing and provisioning updates/device registration, verifies the signed app and bundle identifier, installs using xcrun devicectl and launches by default. On the first install, pass --team with the Team ID of the Apple Account currently signed into Xcode, or enter it interactively. The script remembers the team only after a successful signed build, in ignored iphone/.build/device/team-id. Subsequent installs reuse it unless --team or SMART_HOME_DEVELOPMENT_TEAM overrides it. A No Account for Team error invalidates a matching cached team and asks you to sign in again or choose the correct team. It never selects a team from old Keychain certificates. To find your Team ID, choose the Personal Team under SmartHome > Signing & Capabilities in the generated Xcode project and inspect DEVELOPMENT_TEAM in Build Settings. You can set SMART_HOME_DEVELOPMENT_TEAM, SMART_HOME_DEVICE_ID and SMART_HOME_BUNDLE_ID in your shell. The default bundle ID is com.captiondylan.smartsoil; only override it when needed for your account, and keep it stable across reinstalls to preserve the same application identity/data. No developer ID or credentials are hardcoded. The script never uninstalls the existing application.

Use --build-only to stop after signed build. Build products and install-Debug.log/install-Release.log are kept in iphone/.build/device/ (ignored by Git). Personal mode disables Hotspot Configuration; use manual system Wi-Fi pairing. Only use --hotspot when your signing team/profile supports that entitlement. No Push Notifications entitlement is enabled. Free signing profiles may expire and need rebuilding/reinstalling. For signed launch failures, follow the device's trust/Developer Mode prompts; the script cannot grant those permissions. No physical board or pump is required to install the app; do not connect a pump during initial hardware tests.

## Architecture

- Models.swift / Wire.swift: exact camelCase Go/firmware models, nullable fields, extensible JSON values, RFC3339 with optional fractional seconds.
- Repository.swift: ViewModel-facing protocols for home, device, provisioning and local control.
- HTTPClient.swift: HTTPS only, no redirects, system trust for Go; QR leaf SHA-256 trust for each local device.
- Identity.swift: per-origin Ed25519 installation identity, Keychain, access/refresh tokens, coalesced token renewal; read-only retry after 401.
- RemoteRepository.swift: home/room creation, device snapshot/state/config/history, commands, claim lifecycle, single connection WSS event stream.
- LocalRepository.swift: authenticated LAN commands with one-time challenge; pinned AP configuration; per-device Keychain credentials.
- Discovery.swift: cancellable Bonjour browse only; no discovery started by app shell.
- HybridRepository.swift: LAN-first state and control after verifying device identity; cloud fallback only before dispatch. An uncertain write is not replayed on another route. Config writes are cloud-only. Cache is in memory and explicitly marked cached.
- MockRepository.swift: sample/empty fixtures, bounded simulated manual watering and version checks. Does not simulate hardware cooldown/automation fully.
- Environment.swift: constructs explicit live dependency graph; not used by default shell.

## Remaining integration gates

All development PRs #1–#10 are merged into main. ESP firmware compiled and passed controller/Ed25519 host tests, but physical TLS, SoftAP, LAN discovery, revocation and timing remain unverified. The app has not performed device-side interoperability tests. LAN config writes and local/cloud command history reconciliation are not yet supported by firmware; do not represent them as complete.

Settings Studio now provides tested HTTPS server configuration, identity diagnostics, QR/SoftAP setup, Keychain persistence, manual hotspot fallback, permission guidance and management. Automatic Bonjour endpoint resolution, WSS reconnect/backoff and snapshot reconciliation, and identity recovery remain incomplete. No background commands or automatic pump start retry. History is cloud moisture history. If commandOutcomeUnknown occurs, query state and read command status; do not resend the start. WSS event processing must refresh snapshots on reconnect or overflow.

No view initiates direct network I/O. HomeStudioRoot and HomeOverview invoke HomeStudioModel; the former diagnostic FoundationView is not launched. Use HIG references pinned by .design-rules and the confirmed design for 4B onward. Actual Dynamic Type, VoiceOver, contrast, iPad split view and glass appearance require simulator/device review. Do not advance to the next UI subphase without approval.

## Setup Studio (4D)

The Add Device sheet now implements the full six-step flow using MockSetupService by default. See SETUP_STUDIO.md for the explicit Debug HTTPS server configuration, supported signing capability/manual hotspot fallback, private QR payload, pending Keychain recovery, verified LAN endpoint and hardware acceptance gates. Real server mode is opt-in through Settings Studio; no push capability yet.

## Welcome Studio (4E)

First use opens the home UI directly, with an optional dismissible guide. The explicit Debug live server connection requires tapping Connect Service once per app launch; no automatic local traffic on startup. Help opens the contextual permissions guide. A session-only LAN routing gate enables LAN-first control after an explicit successful Bonjour browse check. Camera is requested only by the Scan button; manual pairing remains available. See WELCOME_STUDIO.md for status semantics, recovery and verification.

## Settings Studio (4F)

Settings now contains home/room/device management, connection and identity diagnostics, permissions and about. A tested HTTPS server origin can be saved from the app and becomes active after cold restart and explicit Connect Service; stored selection overrides the earlier Debug environment variable. See SETTINGS_STUDIO.md for origin scoping, physical disconnect before unbind and remaining integration gates.
