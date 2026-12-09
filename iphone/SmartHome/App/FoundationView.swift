import SwiftUI
import Observation
import SmartHomeCore

@Observable @MainActor
final class FoundationViewModel {
    enum Phase { case idle, loading, ready, failed }
    private let repository: any HomeRepository
    private(set) var phase: Phase = .idle
    private(set) var deviceCount = 0
    init(repository: any HomeRepository) { self.repository = repository }
    func load() async {
        guard phase != .loading else { return }
        phase = .loading
        do {
            let snapshot = try await repository.snapshot()
            try Task.checkCancellation()
            deviceCount = snapshot.devices.count
            phase = .ready
        } catch is CancellationError { phase = .idle }
        catch { phase = .failed }
    }
}

// Temporary stage-4A diagnostic shell, not the approved Home screen.
struct FoundationView: View {
    let model: FoundationViewModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Development preview", systemImage: "hammer")
                    .font(.headline)
                Text("Smart Home").font(.largeTitle.bold())
                Text("Mock mode — no physical devices are controlled.")
                    .foregroundStyle(.secondary)
                switch model.phase {
                case .idle, .loading:
                    ProgressView("Loading demo data")
                case .ready:
                    Label("Demo data ready", systemImage: "checkmark.circle")
                    Text("Devices: \(model.deviceCount)")
                case .failed:
                    Label("Unable to load demo data", systemImage: "exclamationmark.triangle")
                    Button("Retry") { Task { await model.load() } }.frame(minHeight: 44)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .task { await model.load() }
    }
}
