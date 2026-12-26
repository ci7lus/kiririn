#if os(iOS)
    import SwiftUI
    import Testing
    import UIKit

    @testable import kiririn

    @MainActor
    struct PlayerInfoSheetTests {
        /// パネルが隣の映像を取り込むと、映像が更新されるたびに画面全体が合成し直される。
        @available(iOS 26, *)
        @Test func sheetDoesNotPickUpTheAdjacentVideo() async throws {
            let glass = try await colorChange(
                of: Color.clear.glassEffect(.regular, in: .rect),
                betweenVideos: (.red, .blue))
            // 取り込みを検出できることを、ガラス効果そのもので確かめる。
            try #require(glass > 0.02)

            let sheet = try await colorChange(
                of: PlayerInfoSheet(playable: nil, isVisible: .constant(true)),
                betweenVideos: (.red, .blue))
            #expect(sheet < 0.005)
        }

        @available(iOS 26, *)
        @Test func sheetShowsTheContentBehindIt() async throws {
            let sheet = try await colorChange(
                of: PlayerInfoSheet(playable: nil, isVisible: .constant(true)),
                betweenBackgrounds: (.white, .gray))
            #expect(sheet > 0.02)
        }

        private func colorChange(
            of sheet: some View,
            betweenVideos videos: (Color, Color) = (.black, .black),
            betweenBackgrounds backgrounds: (Color, Color) = (.white, .white)
        ) async throws -> Double {
            let first = try await averageColor(
                of: sheet, video: videos.0, background: backgrounds.0)
            let second = try await averageColor(
                of: sheet, video: videos.1, background: backgrounds.1)
            return zip(first, second).map { abs($0 - $1) }.max() ?? 0
        }

        /// 映像の4ポイント下にパネルを置き、パネル上部の平均色を0から1で返す。
        private func averageColor(
            of sheet: some View, video: Color, background: Color
        ) async throws -> [Double] {
            let videoHeight: CGFloat = 220
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 780)
            window.overrideUserInterfaceStyle = .light
            window.rootViewController = UIHostingController(
                rootView: VStack(spacing: 0) {
                    video.frame(height: videoHeight)
                    ZStack {
                        background
                        sheet.padding(.top, 4)
                    }
                }
                .ignoresSafeArea())
            window.isHidden = false
            defer { window.isHidden = true }
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(500))

            let sample = CGRect(x: 80, y: videoHeight + 8, width: 230, height: 60)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: sample.size, format: format).image { _ in
                window.drawHierarchy(
                    in: window.bounds.offsetBy(dx: -sample.minX, dy: -sample.minY),
                    afterScreenUpdates: true)
            }
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try #require(
                CGContext(
                    data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.interpolationQuality = .high
            context.draw(
                try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return pixel.prefix(3).map { Double($0) / 255 }
        }
    }
#endif
