import Foundation
import Testing
@testable import MacPGP

@Suite("PreviewMetadataFormatter Tests")
struct PreviewMetadataFormatterTests {
    @Test("key IDs use fingerprint grouping")
    func keyIDsUseFingerprintGrouping() {
        #expect(PreviewMetadataFormatter.keyID("abcd 1234-ef56:7890") == "ABCD 1234 EF56 7890")
    }

    @Test("file sizes use the file byte-count style")
    func fileSizesUseFileByteCountStyle() {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file

        #expect(PreviewMetadataFormatter.fileSize(1_572_864) == formatter.string(fromByteCount: 1_572_864))
    }

    @Test("dates use the medium date and short time style")
    func datesUseMediumDateAndShortTimeStyle() {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        #expect(PreviewMetadataFormatter.date(date) == formatter.string(from: date))
    }
}
