import Foundation
import Security
import CryptoKit

public enum TrustPolicy: Sendable, Equatable {
    case system
    case leafSHA256(String)
}

enum PinnedLeafTrust {
    static func matches(_ der: Data, expected: String) -> Bool {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined() == expected.lowercased()
    }

    /// The QR fingerprint is the out-of-band trust anchor, not a CA or hostname.
    /// Only evaluate an anchor after matching the exact peer leaf.
    static func evaluate(_ trust: SecTrust, leaf: SecCertificate, expected: String) -> Bool {
        guard matches(SecCertificateCopyData(leaf) as Data, expected: expected) else { return false }
        guard SecTrustSetPolicies(trust, SecPolicyCreateBasicX509()) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }
}

final class HTTPSDelegate: NSObject, URLSessionTaskDelegate, URLSessionDelegate, @unchecked Sendable {
    private let policy: TrustPolicy
    private let host: String
    private let port: Int
    init(policy: TrustPolicy, host: String, port: Int) {
        self.policy = policy
        self.host = host
        self.port = port
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward credentials or commands through redirects.
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard case .leafSHA256(let expected) = policy else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host.caseInsensitiveCompare(host) == .orderedSame,
              challenge.protectionSpace.port == port,
              let trust = challenge.protectionSpace.serverTrust,
              let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = certificates.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        guard PinnedLeafTrust.matches(SecCertificateCopyData(leaf) as Data, expected: expected) else {
            print("Local TLS certificate pin mismatch")
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        guard PinnedLeafTrust.evaluate(trust, leaf: leaf, expected: expected) else {
            print("Local TLS pinned anchor evaluation failed")
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        print("Local TLS certificate pin and anchor matched")
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

public final class HTTPClient: @unchecked Sendable {
    let origin: URL
    let session: URLSession
    public init(origin: URL, trust: TrustPolicy = .system) throws {
        guard let components = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, ServerConfiguration.validServicePath(components.percentEncodedPath),
              components.port.map({ (1...65535).contains($0) }) ?? true else { throw SmartHomeError.invalidEndpoint }
        // The fixed provisioning address is never a cloud endpoint.
        if host == "192.168.4.1" {
            guard case .leafSHA256 = trust, components.port == 8443 else { throw SmartHomeError.invalidEndpoint }
        }
        if case .leafSHA256(let pin) = trust {
            guard components.path.isEmpty || components.path == "/",
                  pin.utf8.count == 64, pin.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { throw SmartHomeError.invalidEndpoint }
        }
        self.origin = origin
        let config = URLSessionConfiguration.ephemeral
        if case .leafSHA256 = trust {
            // RSA handshake on ESP8266 can be slow; preserve the short cloud timeout.
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 30
        } else {
            config.timeoutIntervalForRequest = 8
            config.timeoutIntervalForResource = 15
        }
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: config, delegate: HTTPSDelegate(policy: trust, host: host, port: components.port ?? 443), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    func url(path: String, query: [URLQueryItem] = []) throws -> URL {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.contains(".."), !path.contains("?"), !path.contains("#"),
              var parts = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { throw SmartHomeError.invalidEndpoint }
        let base = parts.path == "/soil" || parts.path == "/soil/" ? "/soil" : ""
        parts.path = base + path
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw SmartHomeError.invalidEndpoint }
        return url
    }
    func request<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [],
                               token: String? = nil, body: [String: JSONValue]? = nil) async throws -> T {
        var req = URLRequest(url: try url(path: path, query: query))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            guard !token.isEmpty, token.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw SmartHomeError.invalidInput }
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = try Wire.encoder().encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw SmartHomeError.invalidResponse }
        if !(200..<300).contains(http.statusCode) {
            let code = (try? Wire.decoder().decode(Envelope<JSONValue>.self, from: data))?.code ?? "HTTP_ERROR"
            throw SmartHomeError.rejected(status: http.statusCode, code: code)
        }
        guard let result = try? Wire.decoder().decode(Envelope<T>.self, from: data),
              result.code == "OK", let payload = result.data else { throw SmartHomeError.invalidResponse }
        return payload
    }
    func webSocket(token: String) throws -> URLSessionWebSocketTask {
        var parts = URLComponents(url: try url(path: "/api/v1/ws/client"), resolvingAgainstBaseURL: false)
        parts?.scheme = "wss"
        guard let url = parts?.url else { throw SmartHomeError.invalidEndpoint }
        var req = URLRequest(url: url)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return session.webSocketTask(with: req)
    }
}
