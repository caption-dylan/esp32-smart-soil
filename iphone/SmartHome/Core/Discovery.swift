import Foundation
import Network

public struct DiscoveredService: Sendable, Hashable {
    public let name: String
    public let type: String
    public let domain: String
}
public enum DiscoveryEvent: Sendable {
    case services([DiscoveredService])
    case waiting
    case failed
}
public enum LocalDiscovery {
    // Start only in response to a user-initiated discovery action.
    public static func browse() -> AsyncStream<DiscoveryEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let browser = NWBrowser(for: .bonjour(type: "_smarthome._tcp", domain: "local."), using: .tcp)
            browser.browseResultsChangedHandler = { results, _ in
                let services = results.compactMap { result -> DiscoveredService? in
                    guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
                    return DiscoveredService(name: name, type: type, domain: domain)
                }
                continuation.yield(.services(Array(Set(services)).sorted { $0.name < $1.name }))
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .waiting: continuation.yield(.waiting)
                case .failed: continuation.yield(.failed); continuation.finish()
                case .cancelled: continuation.finish()
                default: break
                }
            }
            continuation.onTermination = { _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "smarthome.discovery"))
        }
    }
}
