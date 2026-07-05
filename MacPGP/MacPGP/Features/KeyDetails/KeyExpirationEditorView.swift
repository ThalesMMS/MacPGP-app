import SwiftUI

struct KeyExpirationEditorView: View {
    let key: PGPKeyModel
    let onUpdated: (PGPKeyModel) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(KeyringService.self) private var keyringService
    @State private var expirationService = KeyExpirationService.shared
    @State private var passphrase = ""
    @State private var selectedDate: Date
    @State private var errorMessage: String?
    @State private var isProcessing = false
    @State private var updateTask: Task<Void, Never>?

    init(key: PGPKeyModel, onUpdated: @escaping (PGPKeyModel) -> Void) {
        self.key = key
        self.onUpdated = onUpdated

        let defaultDate = key.expirationDate.flatMap {
            $0 > Date() ? $0 : nil
        } ?? Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
        _selectedDate = State(initialValue: Calendar.current.startOfDay(for: defaultDate))
    }

    var body: some View {
        let validationIssues = expirationService.validateExpirationDate(normalizedSelectedDate, forKey: key)

        NavigationStack {
            Form {
                Section("keydetails.key") {
                    Text(key.displayName)
                        .font(.headline)
                    Text(key.shortKeyID)
                        .font(.caption)
                        .fontDesign(.monospaced)
                        .foregroundStyle(.secondary)
                }

                Section("settings.expiration") {
                    DatePicker(
                        "New Expiration Date",
                        selection: Binding(
                            get: { selectedDate },
                            set: { selectedDate = normalizedDate($0) }
                        ),
                        in: minimumSelectableDate...,
                        displayedComponents: [.date]
                    )

                    ForEach(validationIssues, id: \.self) { issue in
                        Text(issue.message)
                            .font(.caption)
                            .foregroundStyle(issue.severity == .warning ? .orange : .red)
                    }
                }

                Section("keygen.passphrase") {
                    PassphraseField(title: "Passphrase", passphrase: $passphrase)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("keydetails.edit_expiration")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("keygen.cancel") {
                        guard !isProcessing else { return }
                        dismiss()
                    }
                    .disabled(isProcessing)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("keydetails.update") {
                        updateExpiration()
                    }
                    .disabled(isProcessing || passphrase.isEmpty || hasBlockingValidationIssue)
                }
            }
        }
        .frame(width: 480, height: 360)
        .interactiveDismissDisabled(isProcessing)
        .onDisappear {
            updateTask?.cancel()
            updateTask = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .macPGPDidLock)) { _ in
            // Cancel the in-flight update (it checks Task.isCancelled before
            // applying), clear the passphrase, and dismiss the editor.
            updateTask?.cancel()
            updateTask = nil
            passphrase = ""
            isProcessing = false
            dismiss()
        }
    }

    private var hasBlockingValidationIssue: Bool {
        expirationService.validateExpirationDate(normalizedSelectedDate, forKey: key)
            .contains { $0.severity == .error }
    }

    private var minimumSelectableDate: Date {
        normalizedDate(Date())
    }

    private var normalizedSelectedDate: Date {
        normalizedDate(selectedDate)
    }

    private func normalizedDate(_ date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }

    private func updateExpiration() {
        guard !isProcessing else { return }

        isProcessing = true
        errorMessage = nil

        let expirationDate = normalizedSelectedDate
        updateTask = Task { @MainActor in
            defer {
                isProcessing = false
                updateTask = nil
            }

            do {
                let updatedKey = try await extendExpirationAndPersist(expirationDate: expirationDate)
                guard !Task.isCancelled else { return }
                onUpdated(updatedKey)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.userFacingMessage
            }
        }
    }

    private func extendExpirationAndPersist(expirationDate: Date) async throws -> PGPKeyModel {
        let updatedKey = try await expirationService.extendExpirationAsync(
            for: key,
            newExpirationDate: normalizedDate(expirationDate),
            passphrase: passphrase
        )

        try Task.checkCancellation()
        try keyringService.replaceKey(updatedKey)

        return updatedKey
    }
}
