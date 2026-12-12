import CoreGraphics

enum DataBroadcastCaptureCompositor {
    /// データ放送合成用: canvasSize のキャンバスに videoFrame 位置に動画を配置し、データ放送を重ねる
    nonisolated static func composite(
        video: CGImage,
        dataBroadcast: CGImage,
        layout: DataBroadcastCaptureLayout
    ) -> CGImage? {
        let width = Int(layout.canvasSize.width.rounded())
        let height = Int(layout.canvasSize.height.rounded())
        guard width > 0, height > 0 else { return nil }
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }

        let rgb = layout.backgroundColorRGB ?? 0
        context.setFillColor(
            red: CGFloat((rgb >> 16) & 255) / 255,
            green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        if !layout.hidesVideo {
            let videoFrame = CaptureImageGeometry.bitmapFrame(
                fromTopLeft: layout.videoFrame,
                canvasHeight: CGFloat(height)
            )
            context.draw(video, in: videoFrame)
        }

        // データ放送を全体に重ねる
        context.draw(dataBroadcast, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
