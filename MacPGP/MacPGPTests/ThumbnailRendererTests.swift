import AppKit
import Testing
@testable import MacPGP

@MainActor
@Suite("ThumbnailRenderer Tests")
struct ThumbnailRendererTests {
    @Test("renderer returns false without a current graphics context")
    func rendererReturnsFalseWithoutCurrentGraphicsContext() {
        let previousContext = NSGraphicsContext.current
        NSGraphicsContext.current = nil
        defer { NSGraphicsContext.current = previousContext }

        let didRender = ThumbnailRenderer().renderThumbnail(
            for: analysisResult(encodingFormat: .binary),
            in: CGSize(width: 128, height: 128)
        )

        #expect(!didRender)
    }

    @Test("renderer draws binary, armored, and unknown thumbnails into bitmap contexts")
    func rendererDrawsSupportedFormatsIntoBitmapContexts() throws {
        for encodingFormat in [PGPFileAnalyzer.EncodingFormat.binary, .asciiArmored, .unknown] {
            let bitmap = try renderThumbnail(encodingFormat: encodingFormat)
            let cornerPixel = try #require(bitmap.colorAt(x: 4, y: 4))

            #expect(cornerPixel.alphaComponent > 0.9)
        }
    }

    private func renderThumbnail(encodingFormat: PGPFileAnalyzer.EncodingFormat) throws -> NSBitmapImageRep {
        let size = CGSize(width: 160, height: 160)
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        NSGraphicsContext.current = context
        context.cgContext.clear(CGRect(origin: .zero, size: size))

        let didRender = ThumbnailRenderer().renderThumbnail(
            for: analysisResult(encodingFormat: encodingFormat),
            in: size
        )

        #expect(didRender)
        return bitmap
    }

    private func analysisResult(encodingFormat: PGPFileAnalyzer.EncodingFormat) -> PGPFileAnalyzer.AnalysisResult {
        PGPFileAnalyzer.AnalysisResult(
            fileType: .encrypted,
            encodingFormat: encodingFormat,
            isEncrypted: true,
            isSigned: false,
            fileSize: 4096
        )
    }
}
