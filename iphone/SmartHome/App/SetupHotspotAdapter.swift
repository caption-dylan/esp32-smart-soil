import Foundation
import NetworkExtension
import SmartHomeCore

struct SetupHotspotAdapter: SetupHotspot {
    func join(ssid: String, password: String) async throws {
        let configuration = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        configuration.joinOnce = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                if let error = error as NSError?,
                   !(error.domain == NEHotspotConfigurationErrorDomain &&
                     error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue) {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
    func leave(ssid: String) async {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }
}
