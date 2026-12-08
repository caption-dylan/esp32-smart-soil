import SwiftUI
import SmartHomeCore

@main
struct SmartHomeApp: App {
    @State private var model = FoundationViewModel(repository: MockRepository())
    var body: some Scene {
        WindowGroup {
            FoundationView(model: model)
        }
    }
}
