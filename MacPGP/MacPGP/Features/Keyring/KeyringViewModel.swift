import Foundation
import SwiftUI

@MainActor
@Observable
final class KeyringViewModel {
    var searchText: String = ""
    var sortOrder: KeySortOrder = .name
    var filterType: KeyFilterType = .all
    var showingDeleteConfirmation = false
    var keyToDelete: PGPKeyModel?
    var alertTitle: String = String(localized: "common.error", defaultValue: "Error", comment: "Generic error alert title")
    var alertMessage: String?
    var showingAlert = false

    private let keyringService: KeyringService
    private var cleanupRetryKey: PGPKeyModel?

    init(keyringService: KeyringService) {
        self.keyringService = keyringService
    }

    var filteredKeys: [PGPKeyModel] {
        var keys = keyringService.keys

        if !searchText.isEmpty {
            keys = keyringService.search(searchText)
        }

        switch filterType {
        case .all:
            break
        case .secret:
            keys = keys.filter { $0.isSecretKey }
        case .public:
            keys = keys.filter { !$0.isSecretKey }
        case .expired:
            keys = keys.filter { $0.isExpired }
        case .revoked:
            keys = keys.filter { $0.isRevoked }
        }

        switch sortOrder {
        case .name:
            keys.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        case .date:
            keys.sort { $0.creationDate > $1.creationDate }
        case .keyID:
            keys.sort { $0.shortKeyID < $1.shortKeyID }
        }

        return keys
    }

    func confirmDelete(_ key: PGPKeyModel) {
        keyToDelete = key
        showingDeleteConfirmation = true
    }

    func deleteKey() {
        guard let key = keyToDelete else { return }

        do {
            let result = try keyringService.deleteKey(key)
            presentCleanupWarningIfNeeded(result, retryKey: key)
        } catch {
            presentError("Failed to delete key: \(error.localizedDescription)")
        }

        keyToDelete = nil
    }

    var canRetryCleanup: Bool {
        cleanupRetryKey != nil
    }

    func retryDeletedKeyCleanup() {
        guard let key = cleanupRetryKey else { return }

        let result = keyringService.cleanupDeletedKeyArtifacts(for: key)
        if result.cleanupFailures.isEmpty {
            cleanupRetryKey = nil
            alertTitle = String(
                localized: "keyring.cleanup_complete_title",
                defaultValue: "Cleanup Complete",
                comment: "Title after retrying deleted-key cleanup"
            )
            alertMessage = String(
                localized: "keyring.cleanup_complete_message",
                defaultValue: "Cleanup completed.",
                comment: "Message after retrying deleted-key cleanup"
            )
            showingAlert = true
        } else {
            presentCleanupWarningIfNeeded(result, retryKey: key)
        }
    }

    func dismissAlert() {
        cleanupRetryKey = nil
        showingAlert = false
    }

    func presentError(_ message: String) {
        cleanupRetryKey = nil
        alertTitle = String(localized: "common.error", defaultValue: "Error", comment: "Generic error alert title")
        alertMessage = message
        showingAlert = true
    }

    func presentSuccess(_ message: String) {
        cleanupRetryKey = nil
        alertTitle = String(localized: "common.success", defaultValue: "Success", comment: "Generic success alert title")
        alertMessage = message
        showingAlert = true
    }

    private func presentCleanupWarningIfNeeded(_ result: KeyDeletionResult, retryKey: PGPKeyModel) {
        guard let warning = result.userFacingWarning else {
            cleanupRetryKey = nil
            return
        }

        cleanupRetryKey = retryKey
        alertTitle = String(
            localized: "keyring.cleanup_warning_title",
            defaultValue: "Cleanup Warning",
            comment: "Title for non-fatal deleted-key cleanup warning"
        )
        alertMessage = warning
        showingAlert = true
    }

    func exportKey(_ key: PGPKeyModel, includeSecret: Bool) throws -> Data {
        try keyringService.exportKey(key, includeSecretKey: includeSecret, armored: true)
    }
}

enum KeySortOrder: String, CaseIterable, Identifiable {
    case name
    case date
    case keyID

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .name: return String(localized: "keyring.sort.name", defaultValue: "Name", comment: "Sort keys by name")
        case .date: return String(localized: "keyring.sort.date", defaultValue: "Date", comment: "Sort keys by date")
        case .keyID: return String(localized: "keyring.sort.key_id", defaultValue: "Key ID", comment: "Sort keys by key ID")
        }
    }
}

enum KeyFilterType: String, CaseIterable, Identifiable {
    case all
    case secret
    case `public`
    case expired
    case revoked

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return String(localized: "keyring.filter.all", defaultValue: "All Keys", comment: "Filter to show all keys")
        case .secret: return String(localized: "keyring.filter.secret", defaultValue: "Secret Keys", comment: "Filter to show secret keys only")
        case .public: return String(localized: "keyring.filter.public", defaultValue: "Public Keys", comment: "Filter to show public keys only")
        case .expired: return String(localized: "keyring.filter.expired", defaultValue: "Expired", comment: "Filter to show expired keys only")
        case .revoked: return String(localized: "keyring.filter.revoked", defaultValue: "Revoked", comment: "Filter to show revoked keys only")
        }
    }
}
