import Foundation

public enum SmartHomeError: Error, Sendable, Equatable {
    case invalidInput
    case invalidEndpoint
    case invalidResponse
    case rejected(status: Int, code: String)
    case unavailable
    case noLocalCredential
    case commandOutcomeUnknown(id: String)
    case keychain(Int32)
}
public enum Wire {
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let c = try d.singleValueContainer()
            let s = try c.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: s) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: s) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Expected RFC3339 date")
        }
        return decoder
    }
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    public static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
    public static func id(_ value: String) throws -> String {
        guard validID(value) else { throw SmartHomeError.invalidInput }
        return value
    }
}
struct Envelope<T: Decodable>: Decodable {
    let code: String
    let message: String
    let data: T?
}
struct Items<T: Codable & Sendable>: Codable, Sendable {
    let items: [T]?
}
struct Acknowledgement: Codable, Sendable {
    let accepted: Bool?
    let verified: Bool?
    let cancelled: Bool?
    let deleted: Bool?
    let unbound: Bool?
    let revoked: Bool?
    let healthy: Bool?
}
