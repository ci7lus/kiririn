import CoreGraphics

struct DataBroadcastCaptureLayout: Sendable {
    let sourceFrame: CGRect
    let canvasSize: CGSize
    let videoFrame: CGRect
    let backgroundColorRGB: UInt32?
    let hidesVideo: Bool

    init?(
        sourceFrame: CGRect, videoFrame: CGRect, outputHeight: CGFloat,
        backgroundColorRGB: UInt32? = nil, hidesVideo: Bool = false
    ) {
        guard sourceFrame.width > 0, sourceFrame.height > 0,
            videoFrame.width > 0, videoFrame.height > 0,
            outputHeight > 0
        else { return nil }

        let scale = outputHeight / sourceFrame.height
        self.backgroundColorRGB = backgroundColorRGB
        self.hidesVideo = hidesVideo
        self.sourceFrame = sourceFrame
        self.canvasSize = CGSize(width: sourceFrame.width * scale, height: outputHeight)
        self.videoFrame = CGRect(
            x: (videoFrame.minX - sourceFrame.minX) * scale,
            y: (videoFrame.minY - sourceFrame.minY) * scale,
            width: videoFrame.width * scale,
            height: videoFrame.height * scale
        )
    }
}
