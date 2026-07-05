import Foundation
import Testing

@Suite("SettingsView Structure Tests")
struct SettingsViewStructureTests {
    @Test("settings view keeps the expected tabs and key-generation options wired")
    func settingsViewKeepsExpectedTabsAndKeyGenerationOptionsWired() throws {
        let source = try settingsViewSource()

        #expect(source.contains("settings.general"))
        #expect(source.contains("settings.keys"))
        #expect(source.contains("settings.security"))
        #expect(source.contains("settings.backup"))
        #expect(source.contains("settings.keyserver"))
        #expect(source.contains("KeyServerSettingsView()"))
        #expect(source.contains("[KeyAlgorithm.rsa, .ecdsa, .eddsa]"))
    }

    private func settingsViewSource() throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let projectDirectory = testsDirectory.deletingLastPathComponent()
        return try String(
            contentsOf: projectDirectory.appendingPathComponent("MacPGP/Features/Settings/SettingsView.swift"),
            encoding: .utf8
        )
    }
}
