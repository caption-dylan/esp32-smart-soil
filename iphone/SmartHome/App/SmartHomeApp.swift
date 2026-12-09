import SwiftUI
import SmartHomeCore

@main @MainActor
struct SmartHomeApp: App {
    @State private var model: HomeStudioModel
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    private let setupFactory: (@MainActor () -> any SetupService)?
    private let localAccess: LocalAccessGate
    private let diagnostics: (any SettingsDiagnostics)?
    private let activeOrigin: String?
    private let invalidServer: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init() {
        let defaults = UserDefaults.standard
        var value = defaults.bool(forKey: "serverOriginConfigured.v1") ? defaults.string(forKey: "serverOrigin.v1") ?? "" : ""
        #if DEBUG && targetEnvironment(simulator)
        let uiTestConfigured = ProcessInfo.processInfo.environment["SMART_HOME_UI_TEST_CONFIGURED"] == "1"
        if ProcessInfo.processInfo.environment["SMART_HOME_UI_TEST_DEMO"] == "1" || uiTestConfigured {
            // Simulator-only fixture exercises the configured-service UI without any network or real credentials.
            let mock = MockRepository(studio: true)
            _model = State(initialValue: HomeStudioModel(repository: mock, isDemo: !uiTestConfigured))
            setupFactory = { MockSetupService(repository: mock) }
            localAccess = LocalAccessGate()
            diagnostics = nil
            activeOrigin = uiTestConfigured ? "https://example.invalid/soil" : nil
            invalidServer = false
            return
        }
        #endif
        #if DEBUG
        if !defaults.bool(forKey: "serverOriginConfigured.v1") {
            value = ProcessInfo.processInfo.environment["SMART_HOME_SERVER_URL"] ?? ""
        }
        #endif
        if !value.isEmpty, let url = ServerConfiguration.origin(value), let live = try? LiveEnvironment(server: url) {
            _model = State(initialValue: HomeStudioModel(repository: live.home, isDemo: false))
            setupFactory = { live.setup(hotspot: SetupHotspotAdapter()) }
            localAccess = live.localAccess
            diagnostics = LiveSettingsDiagnostics(environment: live)
            activeOrigin = url.absoluteString
            invalidServer = false
        } else {
            _model = State(initialValue: HomeStudioModel(repository: UnconfiguredHomeRepository()))
            setupFactory = nil
            localAccess = LocalAccessGate()
            diagnostics = nil
            activeOrigin = nil
            invalidServer = !value.isEmpty
        }
    }

    var body: some Scene {
        WindowGroup {
            HomeStudioRoot(model: model, setupFactory: setupFactory, localAccess: localAccess,
                           diagnostics: diagnostics, activeOrigin: activeOrigin)
                .safeAreaInset(edge: .top) {
                    if invalidServer {
                        Text("已保存的服务地址无效，请在设置中修正。")
                            .font(.subheadline).padding(8).frame(maxWidth: .infinity)
                            .background { if reduceTransparency { Color(uiColor: .systemBackground) } else { Rectangle().fill(.regularMaterial) } }
                    }
                }
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
