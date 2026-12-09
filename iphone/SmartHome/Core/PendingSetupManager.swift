import Foundation

public struct PendingSetupRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let hardwareID: String
    public let homeID: String
    public let status: String
    public let createdAt: Date?
    public let deviceID: String?

    init(_ session: ProvisioningSession) {
        id = session.id; hardwareID = session.hardwareId; homeID = session.homeId
        status = session.status; createdAt = session.createdAt; deviceID = session.deviceId
    }

    init(missing journal: SetupJournal) {
        id = journal.sessionID; hardwareID = journal.hardwareID; homeID = journal.homeID
        status = "MISSING"; createdAt = nil; deviceID = journal.registeredID
    }

    static func isUnfinished(_ status: String) -> Bool {
        ["PENDING", "EXPIRED", "REGISTERED", "CANCELLED"].contains(status)
    }
}

protocol PendingSetupRemote: Sendable {
    func unfinishedProvisioning() async throws -> [ProvisioningSession]
    func provisioning(sessionID: String) async throws -> ProvisioningSession
    func cancel(sessionID: String) async throws
}
extension RemoteRepository: PendingSetupRemote {}

/// Enumerate existing Keychain journals (including those created by older builds).
/// Never erase installation identity or a completed binding.
public actor PendingSetupManager {
    private let remote: any PendingSetupRemote
    private let store: any SecretStore
    private let prefix: String

    init(remote: any PendingSetupRemote, store: any SecretStore, scope: String) {
        self.remote = remote; self.store = store
        prefix = "setup." + scope + "."
    }

    private func journal(_ hardwareID: String) throws -> SetupJournal? {
        guard Wire.validID(hardwareID) else { throw SmartHomeError.invalidInput }
        guard let data = try store.read(prefix + hardwareID) else { return nil }
        let value = try Wire.decoder().decode(SetupJournal.self, from: data)
        guard value.hardwareID == hardwareID else { throw SmartHomeError.invalidResponse }
        return value
    }

    private func matches(_ record: PendingSetupRecord, _ session: ProvisioningSession) -> Bool {
        record.id == session.id && record.hardwareID == session.hardwareId && record.homeID == session.homeId
    }

    public func records() async throws -> [PendingSetupRecord] {
        let sessions = try await remote.unfinishedProvisioning()
        var rows: [String: PendingSetupRecord] = [:]
        for session in sessions where PendingSetupRecord.isUnfinished(session.status) && session.status != "CANCELLED" {
            rows[session.id] = PendingSetupRecord(session)
        }
        for account in try store.accounts(prefix: prefix) {
            let hardwareID = String(account.dropFirst(prefix.count))
            guard let saved = try journal(hardwareID), rows[saved.sessionID] == nil else { continue }
            let record = PendingSetupRecord(missing: saved)
            do {
                let session = try await remote.provisioning(sessionID: saved.sessionID)
                guard matches(record, session) else { throw SmartHomeError.invalidResponse }
                if PendingSetupRecord.isUnfinished(session.status) { rows[session.id] = PendingSetupRecord(session) }
            } catch SmartHomeError.rejected(let status, _) where status == 404 {
                // An absent session is a local-only stale record. Never delete a device by ID.
                rows[record.id] = record
            }
        }
        return rows.values.sorted {
            let left = $0.createdAt ?? .distantPast, right = $1.createdAt ?? .distantPast
            return left == right ? $0.id < $1.id : left > right
        }
    }

    public func remove(_ record: PendingSetupRecord) async throws {
        let saved = try journal(record.hardwareID)
        if let saved, saved.sessionID == record.id, saved.homeID != record.homeID {
            throw SmartHomeError.invalidResponse
        }
        do {
            let session = try await remote.provisioning(sessionID: record.id)
            guard matches(record, session), PendingSetupRecord.isUnfinished(session.status) else {
                throw SetupIssue.conflict
            }
            if session.status != "CANCELLED" {
                try await remote.cancel(sessionID: record.id)
            }
            let confirmed = try await remote.provisioning(sessionID: record.id)
            guard matches(record, confirmed), confirmed.status == "CANCELLED" else { throw SetupIssue.conflict }
        } catch SmartHomeError.rejected(let status, _) where status == 404 {
            guard record.status == "MISSING", saved?.sessionID == record.id else { throw SetupIssue.conflict }
        }
        // Re-read after awaits: don't remove a newer journal for the same hardware.
        if let current = try journal(record.hardwareID), current.sessionID == record.id, current.homeID == record.homeID {
            try store.remove(prefix + record.hardwareID)
        }
        // Binding secrets belong to the device, not the pending journal. Leave them untouched.
        // The server's cancel endpoint alone can revoke a registered-but-uncompleted device.
    }
}
