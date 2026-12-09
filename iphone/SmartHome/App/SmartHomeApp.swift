import SwiftUI
import SmartHomeCore

@main @MainActor
struct SmartHomeApp: App {
    @State private var model = FoundationViewModel(repository: MockRepository())
    var body: some Scene {
        WindowGroup {
            FoundationView(model: model)
        }
    }
}
