import AppKit
import Foundation

extension DecryptViewModel {
    enum DecryptInput {
        case text(String)
        case files([URL])
    }

    func currentInput() -> DecryptInput? {
        switch sessionState.decryptInputMode {
        case .text:
            let trimmed = sessionState.decryptInputText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .text(trimmed)
        case .file:
            return sessionState.decryptSelectedFiles.isEmpty ? nil : .files(sessionState.decryptSelectedFiles)
        }
    }

    func applyAutoDetection(to input: DecryptInput) {
        switch input {
        case .text(let text):
            if text.contains("-----BEGIN PGP") {
                sessionState.decryptInputMode = .text
            }
        case .files:
            sessionState.decryptInputMode = .file
        }
    }

    var canDecryptFromClipboard: Bool {
        guard let clipboardText = NSPasteboard.general.string(forType: .string) else {
            return false
        }

        return sessionState.decryptInputMode == .text &&
        !keyringService.secretKeys().isEmpty &&
        (sessionState.decryptAutoDetectKey || sessionState.decryptSelectedKey != nil) &&
        !clipboardText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func pasteFromClipboard() {
        if let string = NSPasteboard.general.string(forType: .string) {
            sessionState.decryptInputText = string
        }
    }

    func copyOutputToClipboard() {
        NSPasteboard.general.clearContents()
        let content: String
        if !sessionState.decryptOutputFiles.isEmpty {
            content = sessionState.decryptOutputFiles.map(\.path).joined(separator: "\n")
        } else {
            content = sessionState.decryptOutputText
        }
        NSPasteboard.general.setString(content, forType: .string)
    }

    func revealOutputFilesInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting(sessionState.decryptOutputFiles)
    }

    func requestChoosingOutputLocation() {
        requestOutputFolderPicker = true
    }

    func didChooseOutputLocation(_ url: URL?) {
        requestOutputFolderPicker = false
        if let url {
            sessionState.decryptOutputLocation = url
        }
    }
}
