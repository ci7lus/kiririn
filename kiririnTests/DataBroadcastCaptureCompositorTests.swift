import CoreGraphics
import Foundation
import Testing

@testable import kiririn

struct DataBroadcastCaptureCompositorTests {
    @Test func preservesTheReceiverBackgroundOutsideTheVideo() throws {
        let layout = try #require(
            DataBroadcastCaptureLayout(
                sourceFrame: CGRect(x: 0, y: 0, width: 4, height: 4),
                videoFrame: CGRect(x: 1, y: 1, width: 2, height: 2), outputHeight: 4,
                backgroundColorRGB: 0xffffff))
        let image = try #require(
            DataBroadcastCaptureCompositor.composite(
                video: solidImage(red: 1), dataBroadcast: solidImage(alpha: 0), layout: layout))
        #expect(try pixel(image, x: 0, y: 0) == [255, 255, 255, 255])
        #expect(try pixel(image, x: 2, y: 2) == [255, 0, 0, 255])
    }

    @Test func hidesNativeVideoWhenTheBroadcastRequestsIt() throws {
        let layout = try #require(
            DataBroadcastCaptureLayout(
                sourceFrame: CGRect(x: 0, y: 0, width: 4, height: 4),
                videoFrame: CGRect(x: 0, y: 0, width: 4, height: 4), outputHeight: 4,
                backgroundColorRGB: 0xffffff, hidesVideo: true))
        let image = try #require(
            DataBroadcastCaptureCompositor.composite(
                video: solidImage(red: 1), dataBroadcast: solidImage(alpha: 0), layout: layout))
        #expect(try pixel(image, x: 2, y: 2) == [255, 255, 255, 255])
    }

    @Test func keepsBlackFallbackAndDrawsTheBroadcastAboveVideo() throws {
        let layout = try #require(
            DataBroadcastCaptureLayout(
                sourceFrame: CGRect(x: 0, y: 0, width: 4, height: 4),
                videoFrame: CGRect(x: 1, y: 1, width: 2, height: 2), outputHeight: 4))
        let plain = try #require(
            DataBroadcastCaptureCompositor.composite(
                video: solidImage(red: 1), dataBroadcast: solidImage(alpha: 0), layout: layout))
        #expect(try pixel(plain, x: 0, y: 0) == [0, 0, 0, 255])
        let overlay = try #require(
            DataBroadcastCaptureCompositor.composite(
                video: solidImage(red: 1), dataBroadcast: solidImage(blue: 1), layout: layout))
        #expect(try pixel(overlay, x: 2, y: 2) == [0, 0, 255, 255])
    }

    private func solidImage(red: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1) throws
        -> CGImage
    {
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                    | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0, blue: blue, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.makeImage())
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let context = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                    | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let index = y * context.bytesPerRow + x * 4
        return Array(UnsafeBufferPointer(start: data.advanced(by: index), count: 4))
    }
}
