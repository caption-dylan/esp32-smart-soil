import Foundation
import Network

// Apple TN3179: Bonjour policy denial is operation-specific, not global authorization.
public struct BonjourPermissionProbe: LANPermissionProbe {
    public init() {}
    public func check() async -> LANAccessObservation {
        let browser = NWBrowser(for: .bonjour(type: "_smarthome._tcp", domain: "local."), using: .tcp)
        let events = AsyncStream<LANAccessObservation>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            browser.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    continuation.yield(.reachable); continuation.finish()
                case .waiting(let error):
                    // Wait through the initial system prompt; report policy denial only if it persists.
                    if case .dns(let code) = error, code == -65570 {
                        continuation.yield(.blocked)
                    }
                case .failed(let error):
                    if case .dns(let code) = error, code == -65570 { continuation.yield(.blocked) }
                    else { continuation.yield(.inconclusive) }
                    continuation.finish()
                case .cancelled: continuation.finish()
                default: break
                }
            }
            continuation.onTermination = { _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "smarthome.permission-probe"))
        }
        defer { browser.cancel() }
        // PolicyDenied can occur while the system prompt is visible. Allow a bounded
        // observation window, and never treat an empty browse as permission denial.
        return await withTaskGroup(of: LANAccessObservation.self) { group in
            group.addTask {
                var last: LANAccessObservation = .inconclusive
                for await event in events {
                    last = event
                    if event == .reachable || event == .inconclusive { return event }
                }
                return last
            }
            group.addTask {
                do { try await Task.sleep(for: .seconds(12)) } catch { return .inconclusive }
                browser.cancel()
                return .inconclusive
            }
            let result = await group.next() ?? .inconclusive
            // On timeout, cancellation causes the reader to return its last observed
            // policy state; distinguish it from a generic timeout when available.
            if result == .inconclusive {
                let observed = await group.next()
                group.cancelAll()
                return observed == .blocked ? .blocked : result
            }
            group.cancelAll()
            return result
        }
    }
}
