import Foundation
import Network

// Apple TN3179: Bonjour policy denial is operation-specific, not global authorization.
public struct BonjourPermissionProbe: LANPermissionProbe {
    private enum Event: Sendable { case ready, policyDenied, waiting, failure, timeout }
    public init() {}
    public func check() async -> LANAccessObservation {
        let browser = NWBrowser(for: .bonjour(type: "_smarthome._tcp", domain: "local."), using: .tcp)
        let events = AsyncStream<Event> { continuation in
            browser.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.yield(.ready); continuation.finish()
                case .waiting(let error):
                    if case .dns(let code) = error, code == -65570 { continuation.yield(.policyDenied) }
                    else { continuation.yield(.waiting) }
                case .failed(let error):
                    if case .dns(let code) = error, code == -65570 { continuation.yield(.policyDenied) }
                    else { continuation.yield(.failure) }
                    continuation.finish()
                case .cancelled: continuation.finish()
                default: break
                }
            }
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(12)) }
                catch { return }
                continuation.yield(.timeout)
                continuation.finish()
            }
            continuation.onTermination = { _ in timeout.cancel(); browser.cancel() }
            browser.start(queue: DispatchQueue(label: "smarthome.permission-probe"))
        }
        defer { browser.cancel() }
        var blocked = false
        for await event in events {
            switch event {
            case .ready: return .reachable
            case .policyDenied: blocked = true
            case .waiting: blocked = false
            case .failure: return .inconclusive
            case .timeout: return blocked ? .blocked : .inconclusive
            }
        }
        return Task.isCancelled ? .inconclusive : blocked ? .blocked : .inconclusive
    }
}
