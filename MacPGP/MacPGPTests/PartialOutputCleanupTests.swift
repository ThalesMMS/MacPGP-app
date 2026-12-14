//
//  PartialOutputCleanupTests.swift
//  MacPGPTests
//
//  Coverage for issue #177: streamed crypto output is owner-only, and
//  `.macpgp-*.part` leftovers from a killed operation are swept the next time
//  MacPGP writes to that folder, while fresh temp files are kept.
//

import Foundation
@testable import MacPGP
import RNPKit
import Testing

@Suite("Partial output cleanup (#177)")
struct PartialOutputCleanupTests {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPGP-PartialOutput-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeFile(_ name: String, in directory: URL, modified: Date) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("partial".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    @Test("stale .part files are removed; fresh and unrelated files are kept")
    func testRemovesOnlyStalePartialOutputs() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let old = now.addingTimeInterval(-(SecureScopedFileAccess.stalePartialOutputAge + 60))

        let stale = try makeFile(".macpgp-\(UUID().uuidString).part", in: directory, modified: old)
        let fresh = try makeFile(".macpgp-\(UUID().uuidString).part", in: directory, modified: now)
        let unrelated = try makeFile("report.part", in: directory, modified: old)
        let notAUUID = try makeFile(".macpgp-notes.part", in: directory, modified: old)
        let staleDirectory = directory.appendingPathComponent(".macpgp-\(UUID().uuidString).part", isDirectory: true)
        try FileManager.default.createDirectory(at: staleDirectory, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: staleDirectory.path)

        SecureScopedFileAccess.removeStalePartialOutputs(in: directory, now: now)

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(FileManager.default.fileExists(atPath: notAUUID.path))
        #expect(FileManager.default.fileExists(atPath: staleDirectory.path))
    }

    @Test("writing into a folder sweeps its stale leftovers")
    func testWriteSweepsStaleLeftovers() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = Date().addingTimeInterval(-(SecureScopedFileAccess.stalePartialOutputAge + 60))
        let stale = try makeFile(".macpgp-\(UUID().uuidString).part", in: directory, modified: old)

        let output = directory.appendingPathComponent("output.txt")
        try SecureScopedFileAccess.writeFileWithoutOverwriting(finalOutput: output, scopedBy: nil) { tempPath in
            try Data("done".utf8).write(to: URL(fileURLWithPath: tempPath))
        }

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test("cancellable streamed decryption output is owner-only")
    func testCancellableDecryptionOutputIsOwnerOnly() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let generator = KeyGenerator()
        let key = try generator.generate(for: "partial-output@example.com", passphrase: "TestPassword123!")
        let encrypted = directory.appendingPathComponent("message.gpg")
        try RNP.encrypt(Data("secret".utf8), addSignature: false, using: [key]).write(to: encrypted)

        let output = directory.appendingPathComponent("message.txt")
        let material = KeyringDecryptionMaterial(key: key)
        try SecureScopedFileAccess.writeFileWithoutOverwriting(finalOutput: output, scopedBy: nil) { tempPath in
            try material.decryptFile(
                inputPath: encrypted.path,
                outputPath: tempPath,
                passphrase: "TestPassword123!",
                isCancelled: { false }
            )
        }

        let permissions = try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }
}
