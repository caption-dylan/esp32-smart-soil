# Smart Home — Stage 4A

iOS/iPadOS 17+ Smart Home Studio. Normal launches never populate example homes, rooms, devices or history: configure a real HTTPS server in Settings, reopen the app, and explicitly connect. Mock data is reserved for unit tests and explicitly opted-in Debug simulator UI tests. Foreground read-only device polling updates pump state without toggling the full-refresh flag.

## Build on Mac

    cd iphone
    brew install xcodegen
    xcodegen generate
    open SmartHome.xcodeproj

Choose an iPhone or iPad simulator in Xcode. For physical device use a personal signing team and unique bundle identifier. No push entitlement, hotspot entitlement or traditional sign-in is required by this stage. Project is generated from project.yml (not checked-in pbxproj). Swift package contains the core, no third-party runtime dependencies.

    swift test
    xcodebuild -project SmartHome.xcodeproj -scheme SmartHome -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

## Signed release package (IPA)

Create a signed Release archive and export an installable IPA using the same XcodeGen signing configuration as the device installer:

```bash
# Export a signed Development IPA (default; for registered development devices)
bash iphone/build-release.sh

# Specify the Apple Developer Team and bundle ID
bash iphone/build-release.sh --team ABCDE12345 --bundle-id com.captiondylan.smartsoil

# Export and install directly to a connected, registered iPhone
bash iphone/build-release.sh --team ABCDE12345 --install --device YOUR_DEVICE_UDID

# Include Hotspot Configuration only when the selected team/profile supports it
bash iphone/build-release.sh --hotspot
```

The script archives with automatic signing and provisioning updates, exports and verifies the signed IPA, then writes `dist/iphone/SmartHome-development.ipa` (or the selected export method). Before publishing or installing, `scripts/verify-signing-profile.py` validates the embedded profile's expiry (warning within 24 hours), Team ID, application identifier, profile type, registered-device list, actual signed-app entitlements, and the exact signing certificate against the profile's DeveloperCertificates and certificate expiry. `install.sh` additionally requires the selected iPhone UDID to be present in the development profile and stops before installation if any check fails. Both build paths request Xcode automatic provisioning updates; if Xcode still returns an expired profile, the script refuses to publish/install it and reports that the profile must be refreshed. The validator requires macOS `security`, `codesign` and `openssl` tools. Supported export methods are `development`, `ad-hoc` and `app-store-connect`; distribution methods require the corresponding Apple Developer account, certificates, profiles and capabilities. Development export is the default for personal-device installation. The optional `--install` path installs the exported app with `devicectl`; specify the physical device UDID explicitly. Signing logs and derived data are kept under `iphone/.build/release/`, while the IPA is written to the repository-level `dist/iphone/` directory. Team ID is read from the explicit argument/environment, existing Xcode target settings or the last successfully signed install configuration; it is not hardcoded.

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

The installer regenerates SmartHome.xcodeproj using XcodeGen, selects exactly one eligible physical destination, builds with Xcode automatic development signing and provisioning updates/device registration, verifies the signed app and bundle identifier, installs using xcrun devicectl and launches by default. The installer reads the existing SmartHome target's Team before regenerating the project and preserves that value in the generated project through project.signing.yml. Priority is --team, SMART_HOME_DEVELOPMENT_TEAM, the existing Xcode selection, then the last successfully signed team (ignored iphone/.build/device/team-id). If no team is available, select a Personal Team in Xcode and press Enter to read it, or enter its ID. --list does not regenerate an existing project. No Team ID is committed to Git. A No Account for Team error invalidates a matching cached team and asks you to sign in again or choose the correct team. It never selects a team from old Keychain certificates. To find your Team ID, choose the Personal Team under SmartHome > Signing & Capabilities in the generated Xcode project and inspect DEVELOPMENT_TEAM in Build Settings. You can set SMART_HOME_DEVELOPMENT_TEAM, SMART_HOME_DEVICE_ID and SMART_HOME_BUNDLE_ID in your shell. The default bundle ID is com.captiondylan.smartsoil; only override it when needed for your account, and keep it stable across reinstalls to preserve the same application identity/data. No developer ID or credentials are hardcoded. The script never uninstalls the existing application.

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

Settings now contains home/room/device management, connection and identity diagnostics, permissions and about. The Connection & Diagnostics screen also supports scanning a plain HTTPS server-address QR code (root or /soil); scanning fills the draft, then explicitly test and save. Device pairing QR scanning is separate. A tested HTTPS server origin can be saved from the app and becomes active after cold restart and explicit Connect Service; stored selection overrides the earlier Debug environment variable. See SETTINGS_STUDIO.md for origin scoping, physical disconnect before unbind and remaining integration gates.
