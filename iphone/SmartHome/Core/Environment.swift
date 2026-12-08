import Foundation
import CryptoKit

public struct LiveEnvironment: Sendable {
    public let home: HybridRepository
    public let remote: RemoteRepository
    public let local: KeychainLocalProvider
    public init(server: URL, store: any SecretStore = KeychainStore()) throws {
        let http = try HTTPClient(origin: server)
        let auth = InstallationAuth(client: http, store: store)
        let remote = RemoteRepository(client: http, auth: auth)
        let scope = SHA256.hash(data: Data(server.absoluteString.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let local = KeychainLocalProvider(scope: scope, store: store)
        self.remote = remote
        self.local = local
        self.home = HybridRepository(remote: remote, local: local)
    }
}
