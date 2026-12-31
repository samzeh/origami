import CoreGraphics
import Foundation
import Testing

@testable import OrigamiKit

@Suite("Capture image normalization")
struct ImageNormalizationTests {

    // A ScreenCaptureKit capture has a nil color space and hardware-padded rows;
    // normalization must produce a standard, tightly-packed, color-managed bitmap.

    private func paddedImage(width: Int, height: Int) -> CGImage {
        // Force a stride wider than width*4 to mimic ScreenCaptureKit's row padding,
        // and omit the color space, as ScreenCaptureKit does.
        let stride = (width * 4 + 63) & ~63  // round up to 64 bytes
        var pixels = [UInt8](repeating: 128, count: stride * height)
        let data = CFDataCreate(nil, &pixels, pixels.count)!
        let provider = CGDataProvider(data: data)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    @Test("drops the row padding so the stride is exactly width times four")
    func dropsRowPadding() {
        let padded = paddedImage(width: 1000, height: 100)
        #expect(padded.bytesPerRow > 1000 * 4)  // precondition: the input is padded

        let normalized = ScreenCaptureKitCapturer.normalized(padded)

        #expect(normalized.bytesPerRow == 1000 * 4)
    }

    @Test("preserves the pixel dimensions")
    func preservesDimensions() {
        let normalized = ScreenCaptureKitCapturer.normalized(paddedImage(width: 640, height: 480))

        #expect(normalized.width == 640)
        #expect(normalized.height == 480)
    }

    @Test("gives the image a real color space")
    func givesColorSpace() {
        let normalized = ScreenCaptureKitCapturer.normalized(paddedImage(width: 320, height: 240))

        #expect(normalized.colorSpace != nil)
    }

    @Test("joins a toolbar's picture on above its window's")
    func joinsToolbar() throws {
        func plain(_ gray: CGFloat, _ width: Int, _ height: Int) -> CGImage {
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()!
        }
        let joined = try #require(ScreenCaptureKitCapturer.joined(
            [
                (plain(0, 20, 16), CGRect(x: 0, y: 35, width: 10, height: 8)),
                (plain(1, 20, 4), CGRect(x: 0, y: 33, width: 10, height: 2)),
            ],
            in: CGRect(x: 0, y: 33, width: 10, height: 10), scale: 2
        ))
        #expect(joined.width == 20 && joined.height == 20)
        let bytes = joined.dataProvider!.data! as Data
        // Rows run from the top.
        let rows = (0..<20).map { bytes[$0 * joined.bytesPerRow] }
        #expect(rows == [UInt8](repeating: 255, count: 4) + [UInt8](repeating: 0, count: 16))
    }
}
