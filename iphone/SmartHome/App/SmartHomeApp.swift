import SwiftUI
import SmartHomeCore

@main @MainActor
struct SmartHomeApp: App {
    @State private var model: HomeStudioModel
    private let setupFactory: @MainActor () -> any SetupService
    private let invalidServer: Bool

    init() {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["SMART_HOME_SERVER_URL"], !value.isEmpty {
            if let url = URL(string: value), let live = try? LiveEnvironment(server: url) {
                _model = State(initialValue: HomeStudioModel(repository: live.home, isDemo: false))
                setupFactory = { live.setup(hotspot: SetupHotspotAdapter()) }
                invalidServer = false
                return
            }
            let mock = MockRepository(studio: true)
            _model = State(initialValue: HomeStudioModel(repository: mock, isDemo: true))
            setupFactory = { MockSetupService(repository: mock) }
            invalidServer = true
            return
        }
        #endif
        let mock = MockRepository(studio: true)
        _model = State(initialValue: HomeStudioModel(repository: mock, isDemo: true))
        setupFactory = { MockSetupService(repository: mock) }
        invalidServer = false
    }

    var body: some Scene {
        WindowGroup {
            if invalidServer {
                ContentUnavailableView("远端地址无效", systemImage: "exclamationmark.triangle",
                                       description: Text("请检查调试启动环境中的 HTTPS 服务地址。不会自动切换至真实或演示设备。"))
            } else {
                HomeStudioRoot(model: model, setupFactory: setupFactory)
            }
        }
    }
}
