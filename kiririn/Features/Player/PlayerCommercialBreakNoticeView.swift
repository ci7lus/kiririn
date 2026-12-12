import SwiftUI

struct PlayerCommercialBreakNoticeView: View {
    let playerState: PlayerState
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let notice = playerState.commercialBreakNotice
        let isSkipping = playerState.isSkippingRecommendedCommercial
        let isUndoing = playerState.isUndoingCommercialSkipInNotice
        let undo = isSkipping ? nil : notice.undoInNotice
        let recommendation = isUndoing ? nil : notice.recommendation
        let showsUndo = isUndoing || undo != nil
        let showsSkip = isSkipping || recommendation != nil
        let controls = buttons(
            undo: undo, recommendation: recommendation, isSkipping: isSkipping, isUndoing: isUndoing
        )

        ZStack(alignment: .trailing) {
            if showsSkip || showsUndo {
                Group {
                    if #available(iOS 26, macOS 26, *) {
                        GlassEffectContainer(spacing: 12) {
                            controls
                        }
                    } else {
                        controls.background(.regularMaterial, in: .capsule)
                    }
                }
                .fixedSize()
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showsSkip)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showsUndo)
    }

    private func buttons(
        undo: PlayerCommercialBreakNotice.Countdown?,
        recommendation: PlayerCommercialBreakNotice.Countdown?,
        isSkipping: Bool,
        isUndoing: Bool
    ) -> some View {
        HStack(spacing: 0) {
            if isUndoing || undo != nil {
                let canUndo = !isUndoing && playerState.canUndoCommercialSkipFromNotice
                Button {
                    playerState.undoCommercialSkip(fromNotice: true)
                } label: {
                    buttonSurface(
                        ZStack {
                            if isUndoing {
                                ProgressView().controlSize(.small)
                            } else if let undo {
                                timer(for: undo, showsUndo: true)
                            }
                        }
                        .frame(width: 44, height: 44),
                        isInteractive: canUndo)
                }
                .disabled(!canUndo)
                .accessibilityLabel(isUndoing ? "CMスキップを取り消し中" : "CMスキップを取り消す")
                .accessibilityHint(isUndoing ? "" : "タイマーが切れるまで取り消せます")
                .accessibilityIdentifier("commercialBreak.undo")
                .help(isUndoing ? "CMスキップを取り消し中" : "タイマーが切れるまでCMスキップを取り消せます")
            }

            if recommendation != nil || isSkipping {
                let canSkip = playerState.canSkipRecommendedCommercial
                Button {
                    playerState.skipCommercial(fromRecommendation: true)
                } label: {
                    buttonSurface(
                        HStack(spacing: undo == nil ? 0 : 4) {
                            Group {
                                if isSkipping {
                                    ProgressView()
                                        .controlSize(.small)
                                } else if let recommendation {
                                    timer(for: recommendation)
                                }
                            }
                            .frame(width: undo == nil ? 44 : 26, height: 44)
                            .accessibilityHidden(true)

                            Text("CMスキップ")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(
                                    canSkip || isSkipping ? Color.primary : Color.secondary
                                )
                                .padding(.trailing, 14)
                        }
                        .frame(height: 44),
                        isInteractive: canSkip)
                }
                .disabled(!canSkip)
                .keyboardShortcut(
                    canSkip && playerState.dataBroadcastSession?.inputRequest == nil
                        ? KeyboardShortcut(.return, modifiers: .command) : nil
                )
                .help("CMスキップ（⌘Return）")
                .accessibilityIdentifier("commercialBreak.skip")
                .accessibilityValue(Text(isSkipping ? "スキップ中" : ""))
                .accessibilityActions {
                    if !isSkipping && recommendation != nil {
                        Button("CMスキップの提案を閉じる") {
                            playerState.dismissCommercialBreakRecommendation()
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func buttonSurface(_ label: some View, isInteractive: Bool) -> some View {
        if #available(iOS 26, macOS 26, *) {
            label
                .contentShape(.rect)
                .glassEffect(isInteractive ? .regular.interactive() : .regular, in: .capsule)
                .glassEffectUnion(id: "commercialBreak", namespace: glassNamespace)
        } else {
            label.contentShape(.rect)
        }
    }

    private func timer(
        for countdown: PlayerCommercialBreakNotice.Countdown, showsUndo: Bool = false
    ) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { _ in
            let remaining = countdown.remainingFraction(at: .now)
            ZStack {
                Circle().strokeBorder(.primary.opacity(0.22), lineWidth: 2)
                Circle()
                    .inset(by: 1)
                    .trim(from: 0, to: remaining)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))

                if showsUndo {
                    Image(systemName: PlayerCommercialSkipSymbol.undo)
                        .font(.system(size: 8, weight: .semibold))
                }
            }
        }
        .frame(width: 20, height: 20)
    }
}
