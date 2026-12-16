#if os(iOS)
    import SwiftUI
    import UIKit

    struct ProgramGuideColumnImage: View {
        nonisolated struct Input: Equatable, Sendable {
            let cells: [ProgramGuideCell]
            let size: CGSize
            let top: CGFloat
            let minuteHeight: CGFloat
            let scale: CGFloat
            let colorScheme: ColorScheme
            let titleSize: CGFloat
            let descriptionSize: CGFloat
            let minimumHeightForTimeRange: CGFloat
            let minimumHeightForDescription: CGFloat
        }

        private struct Snapshot {
            let image: UIImage
            let top: CGFloat
            let minuteHeight: CGFloat
        }

        let input: Input
        @State private var snapshot: Snapshot?

        var body: some View {
            Color.clear
                .overlay(alignment: .topLeading) {
                    // 新しい画像が届くまで、直前の画像を元の時刻に合わせて表示する。
                    if let snapshot {
                        let zoom = input.minuteHeight / snapshot.minuteHeight
                        Image(uiImage: snapshot.image)
                            .resizable()
                            .accessibilityHidden(true)
                            .frame(
                                width: input.size.width, height: snapshot.image.size.height * zoom
                            )
                            .offset(y: snapshot.top * zoom)
                    }
                }
                .task(id: input) {
                    guard input.size.width > 0, input.size.height > 0, !input.cells.isEmpty else {
                        snapshot = nil
                        return
                    }
                    let renderer = ProgramGuideColumnRenderer(input: input)
                    guard let image = await renderer.render(), !Task.isCancelled else { return }
                    snapshot = Snapshot(
                        image: image, top: input.top, minuteHeight: input.minuteHeight)
                }
        }
    }

    nonisolated struct ProgramGuideColumnRenderer: Sendable {
        let input: ProgramGuideColumnImage.Input
        let title: BroadcastUIFont
        let detail: BroadcastUIFont
        let time: UIFont
        let textColor: UIColor

        @MainActor init(input: ProgramGuideColumnImage.Input) {
            self.input = input
            title = BroadcastUIFont(size: input.titleSize, weight: .semibold)
            detail = BroadcastUIFont(size: input.descriptionSize, weight: .regular)
            time = .monospacedDigitSystemFont(ofSize: input.descriptionSize, weight: .regular)
            textColor = input.colorScheme == .dark ? .white : .black
        }

        @concurrent func render() async -> UIImage? {
            guard !Task.isCancelled else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = input.scale
            format.preferredRange = .standard
            var environment = EnvironmentValues()
            environment.colorScheme = input.colorScheme
            return UIGraphicsImageRenderer(size: input.size, format: format).image { context in
                let cg = context.cgContext
                for cell in input.cells {
                    guard !Task.isCancelled else { return }
                    cg.setFillColor(cell.background.resolve(in: environment).cgColor)
                    cg.fill(cell.rect)
                    cg.setStrokeColor(cell.border.resolve(in: environment).cgColor)
                    cg.addPath(
                        CGPath(
                            roundedRect: cell.rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                    )
                    cg.strokePath()
                    cg.saveGState()
                    cg.clip(to: cell.rect)
                    drawLabels(in: cell)
                    cg.restoreGState()
                }
            }
        }

        private func drawLabels(in cell: ProgramGuideCell) {
            let rect = cell.rect
            if rect.height < input.titleSize + 16 {
                let font = rect.height < input.titleSize ? detail : title
                var bounds = rect.insetBy(dx: 8, dy: 0)
                // 1行より低い番組枠でもタイトルを組み、枠から出る部分だけを切り取る。
                bounds.size.height = .greatestFiniteMagnitude
                draw(font.styled(cell.label.title, color: textColor), lines: 1, in: &bounds)
                return
            }
            var bounds = rect.insetBy(dx: 8, dy: 8)
            draw(title.styled(cell.label.title, color: textColor), lines: 2, in: &bounds)
            if rect.height >= input.minimumHeightForTimeRange, bounds.size.height > 0 {
                let timeLabel = NSAttributedString(
                    string: cell.label.timeRange,
                    attributes: [.font: time, .foregroundColor: textColor])
                draw(timeLabel, lines: 1, in: &bounds)
            }
            if rect.height >= input.minimumHeightForDescription, bounds.size.height > 0,
                let description = cell.label.description
            {
                draw(detail.styled(description, color: textColor), lines: 3, in: &bounds)
            }
        }

        private func draw(_ text: NSAttributedString, lines: Int, in bounds: inout CGRect) {
            let container = NSTextContainer(size: bounds.size)
            container.maximumNumberOfLines = lines
            container.lineBreakMode = .byTruncatingTail
            container.lineFragmentPadding = 0
            let layout = NSLayoutManager()
            layout.usesFontLeading = false
            layout.addTextContainer(container)
            let storage = NSTextStorage(attributedString: text)
            storage.addLayoutManager(layout)
            defer { storage.removeLayoutManager(layout) }
            let glyphs = layout.glyphRange(for: container)
            layout.drawGlyphs(forGlyphRange: glyphs, at: bounds.origin)
            let height = ceil(layout.usedRect(for: container).height) + 4
            bounds.origin.y += height
            bounds.size.height -= height
        }
    }
#endif
