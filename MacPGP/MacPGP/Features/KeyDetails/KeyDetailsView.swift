import SwiftUI
import UniformTypeIdentifiers

struct KeyDetailsView: View {
    let key: PGPKeyModel
    let onKeyUpdated: (PGPKeyModel) -> Void
    @Environment(KeyringService.self) private var keyringService
    @State private var showingExportSheet = false
    @State private var exportData: Data?
    @State private var exportFileName: String = ""
    @State private var showingDeleteConfirmation = false
    @State private var alertTitle = String(localized: "common.error", defaultValue: "Error", comment: "Generic error alert title")
    @State private var alertMessage: String?
    @State private var showingAlert = false
    @State private var cleanupRetryKey: PGPKeyModel?
    @State private var showingFingerprintVerification = false
    @State private var showingTrustLevelPicker = false
    @State private var showingRevocationManagement = false
    @State private var showingExpirationEditor = false
    @State private var trustLevelPickerPresentationID = UUID()

    init(key: PGPKeyModel, onKeyUpdated: @escaping (PGPKeyModel) -> Void = { _ in }) {
        self.key = key
        self.onKeyUpdated = onKeyUpdated
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerSection
                Divider()
                keyInfoSection
                Divider()
                KeyFingerprintView(fingerprint: currentKey.fingerprint)
                Divider()
                userIDsSection

                if currentKey.expirationWarningLevel != .none {
                    Divider()
                    ExpirationWarningBanner(key: currentKey)
                }

                // Show detailed warning/error for expired or revoked keys
                if currentKey.isExpired || currentKey.isRevoked {
                    Divider()
                    statusWarning
                }
            }
            .padding(24)
            .frame(maxWidth: 600, alignment: .leading)
        }
        .frame(minWidth: 350, maxWidth: .infinity)
        .navigationTitle(currentKey.displayName)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    showTrustLevelPicker()
                } label: {
                    Label("keydetails.set_trust_level", systemImage: "shield.checkered")
                }
                .help("keydetails.set_trust_level_for_this_key")

                Button {
                    showingFingerprintVerification = true
                } label: {
                    Label("keydetails.verify_fingerprint", systemImage: "checkmark.seal")
                }
                .help("keydetails.verify_this_key_s_fingerprint")
                Menu {
                    Button("keyring.export_public_key") {
                        exportKey(includeSecret: false)
                    }

                    if currentKey.isSecretKey {
                        Button("keyring.export_secret_key") {
                            exportKey(includeSecret: true)
                        }
                    }
                } label: {
                    Label("keydetails.export", systemImage: "square.and.arrow.up")
                }

                if currentKey.isSecretKey {
                    Menu {
                        if !currentKey.isRevoked {
                            Button("keydetails.edit_expiration_2") {
                                showingExpirationEditor = true
                            }
                        }

                        Button("keydetails.manage_revocation") {
                            showingRevocationManagement = true
                        }
                    } label: {
                        Label("keydetails.manage_key", systemImage: "slider.horizontal.3")
                    }
                }

                Button(role: .destructive) {
                    showingDeleteConfirmation = true
                } label: {
                    Label("keydetails.delete", systemImage: "trash")
                }
            }
        }
        .confirmationDialog(
            "keyring.delete_key",
            isPresented: $showingDeleteConfirmation
        ) {
            Button("keydetails.delete", role: .destructive) {
                deleteKey()
            }
            Button("keygen.cancel", role: .cancel) {}
        } message: {
            Text(String.localizedStringWithFormat(NSLocalizedString("keydetails.confirm_delete_format", comment: ""), currentKey.displayName))
        }
        .alert(alertTitle, isPresented: $showingAlert) {
            if cleanupRetryKey != nil {
                Button(String(
                    localized: "keyring.retry_cleanup",
                    defaultValue: "Retry Cleanup",
                    comment: "Button to retry deleted-key metadata and Keychain cleanup"
                )) {
                    retryDeletedKeyCleanup()
                }
            }
            Button("common.ok") {
                dismissAlert()
            }
        } message: {
            Text(alertMessage ?? "An error occurred")
        }
        .fileExporter(
            isPresented: $showingExportSheet,
            document: PGPKeyDocument(data: exportData ?? Data()),
            contentType: .data,
            defaultFilename: exportFileName
        ) { result in
            if case .failure(let error) = result {
                presentError("Export failed: \(error.localizedDescription)")
            }
        }
        .sheet(isPresented: $showingTrustLevelPicker) {
            TrustLevelPickerView(key: currentKey) { updatedKey in
                onKeyUpdated(updatedKey)
            }
                .id(trustLevelPickerPresentationID)
        }
        .sheet(isPresented: $showingFingerprintVerification) {
            FingerprintVerificationView(key: currentKey)
        }
        .sheet(isPresented: $showingRevocationManagement) {
            RevocationManagementView(key: currentKey) { updatedKey in
                onKeyUpdated(updatedKey)
            }
        }
        .sheet(isPresented: $showingExpirationEditor) {
            KeyExpirationEditorView(key: currentKey) { updatedKey in
                onKeyUpdated(updatedKey)
            }
            .environment(keyringService)
        }
    }

    private func showTrustLevelPicker() {
        trustLevelPickerPresentationID = UUID()
        showingTrustLevelPicker = true
    }

    private var currentKey: PGPKeyModel {
        keyringService.key(withFingerprint: key.fingerprint) ?? key
    }

    private var headerSection: some View {
        HStack(spacing: 16) {
            Image(systemName: currentKey.isSecretKey ? "key.fill" : "key")
                .font(.system(size: 48))
                .foregroundStyle(currentKey.isSecretKey ? .orange : .secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text(currentKey.displayName)
                    .font(.title)
                    .fontWeight(.semibold)

                if let email = currentKey.email {
                    Text(email)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    KeyBadge(
                        text: currentKey.isSecretKey ? "Secret Key" : "Public Key",
                        color: currentKey.isSecretKey ? .orange : .blue
                    )

                    // Trust level badge (clickable)
                    Button {
                        showTrustLevelPicker()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: currentKey.trustLevel.iconName)
                            Text(String.localizedStringWithFormat(
                                NSLocalizedString("keydetails.trust_inline_format", comment: ""),
                                currentKey.trustLevel.displayName
                            ))
                        }
                        .font(.caption)
                        .fontWeight(.medium)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(currentKey.trustLevel.color.opacity(0.15))
                        .foregroundStyle(currentKey.trustLevel.color)
                        .clipShape(Capsule())
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Trust Level Badge \(currentKey.trustLevel.displayName)")
                    .accessibilityIdentifier("Trust Level Badge \(currentKey.trustLevel.displayName)")
                    .id(currentKey.trustLevel)
                    .buttonStyle(.plain)
                    .help("keydetails.set_trust_level_for_this_key")

                    if currentKey.isVerified {
                        KeyBadge(text: "Verified", color: .green)
                    }

                    if currentKey.isExpired {
                        KeyBadge(text: "Expired", color: .red)
                    }

                    if currentKey.isRevoked {
                        KeyBadge(text: "Revoked", color: .red)
                    }
                }
            }

            Spacer()
        }
    }

    private var keyInfoSection: some View {
        LazyVGrid(columns: [
            GridItem(.flexible()),
            GridItem(.flexible())
        ], alignment: .leading, spacing: 16) {
            LabelValueRow(
                verbatimLabel: "Key ID",
                value: currentKey.shortKeyID,
                style: .keyDetails
            )
            LabelValueRow(
                verbatimLabel: "Algorithm",
                value: currentKey.algorithmDescription,
                style: .keyDetails
            )
            LabelValueRow(
                verbatimLabel: "Created",
                value: currentKey.creationDate.formatted(date: .abbreviated, time: .omitted),
                style: .keyDetails
            )
            LabelValueRow(
                verbatimLabel: "Expires",
                value: currentKey.expirationDate?.formatted(date: .abbreviated, time: .omitted) ?? "Never",
                style: .keyDetails
            )
        }
        .overlay(alignment: .bottomTrailing) {
            if currentKey.isSecretKey && !currentKey.isRevoked {
                Button("keydetails.edit_expiration_2") {
                    showingExpirationEditor = true
                }
                .buttonStyle(.borderless)
                .padding(.top, 8)
            }
        }
    }

    private var userIDsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("keydetails.user_ids")
                .font(.headline)

            ForEach(currentKey.userIDs) { userID in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(userID.name)
                            .fontWeight(.medium)
                        Text(userID.email)
                            .foregroundStyle(.secondary)
                        if let comment = userID.comment {
                            Text(comment)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var statusWarning: some View {
        HStack(spacing: 12) {
            Image(systemName: currentKey.isRevoked ? "xmark.shield.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.title2)

            VStack(alignment: .leading, spacing: 4) {
                if currentKey.isRevoked {
                    Text("keydetails.key_revoked")
                        .fontWeight(.semibold)
                    Text("keydetails.key_revoked_message")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if currentKey.isExpired {
                    Text("keydetails.key_expired")
                        .fontWeight(.semibold)
                    Text("keydetails.key_expired_message")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Actions

    private func exportKey(includeSecret: Bool) {
        do {
            exportData = try keyringService.exportKey(currentKey, includeSecretKey: includeSecret, armored: true)
            let suffix = includeSecret ? "secret" : "public"
            exportFileName = "\(currentKey.displayName.replacingOccurrences(of: " ", with: "_"))_\(suffix).asc"
            showingExportSheet = true
        } catch {
            presentError("Export failed: \(error.localizedDescription)")
        }
    }

    private func deleteKey() {
        do {
            let key = currentKey
            let result = try keyringService.deleteKey(key)
            presentCleanupWarningIfNeeded(result, retryKey: key)
        } catch {
            presentError("Failed to delete key: \(error.localizedDescription)")
        }
    }

    private func retryDeletedKeyCleanup() {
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

    private func dismissAlert() {
        cleanupRetryKey = nil
        showingAlert = false
    }

    private func presentError(_ message: String) {
        cleanupRetryKey = nil
        alertTitle = String(localized: "common.error", defaultValue: "Error", comment: "Generic error alert title")
        alertMessage = message
        showingAlert = true
    }
}
