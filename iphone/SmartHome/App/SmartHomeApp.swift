import SwiftUI
import SmartHomeCore

@main @MainActor
struct SmartHomeApp: App {
    @State private var model = HomeStudioModel(repository: MockRepository(studio: true), isDemo: true)
    var body: some Scene {
        WindowGroup {
            HomeStudioRoot(model: model)
        }
    }
}
