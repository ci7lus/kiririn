//
//  kiririnTests.swift
//  kiririnTests
//

import ARIBStandardKit
import CoreText
import Foundation
import OrderedCollections
import SwiftUI
import Testing

@testable import kiririn

#if os(iOS)
    import UIKit
#endif

struct KiririnTests {

    @Test func audioTrackLabelShowsDualMonoRoles() {
        let track = PlayerAudioTrack(
            id: "audio-1",
            name: "Audio 1",
            channels: 2,
            isDualMono: true
        )
        let selections = PlayerAudioTrackSelection.options(for: track)
        let labels = selections.map {
            PlayerPlaybackOptionCatalog.audioTrackLabel(index: 0, selection: $0)
        }

        #expect(labels == ["トラック1（2ch）主音声", "トラック1（2ch）副音声"])
    }

    @Test func audioTrackLabelDoesNotAddRoleToRegularTrack() {
        let track = PlayerAudioTrack(
            id: "audio-1",
            name: "Audio 1",
            channels: 2,
            isDualMono: false
        )
        let labels = PlayerAudioTrackSelection.options(for: track).map {
            PlayerPlaybackOptionCatalog.audioTrackLabel(index: 0, selection: $0)
        }

        #expect(labels == ["トラック1（2ch）"])
    }

    @Test func dualMonoSelectionTracksLeftAndRightStereoModes() {
        let track = PlayerAudioTrack(
            id: "audio-1",
            name: "Audio 1",
            channels: 2,
            isDualMono: true
        )
        let options = PlayerAudioTrackSelection.options(for: track)
        let selectedOptions = [PlayerAudioStereoMode.left, .right].map {
            PlayerAudioTrackSelection.current(track: track, stereoMode: $0)
        }
        let fallbackSelection = PlayerAudioTrackSelection.current(
            track: track,
            stereoMode: .stereo
        )

        #expect(selectedOptions == options)
        #expect(fallbackSelection == options.first)
    }

    @Test @MainActor func broadcastMarksUseBundledFontWithoutChangingSurroundingText() throws {
        let marks = "🅊🄿🅌🅆🅋🈐🈑🈒🈓🅂🈔🈕🈖🅍🄱🄽🈗🈘🈙🈚🈛🈜🈝🈞🈟🈠🈡🈢🈣🈤🈥🅎㊙🈀🆛🆜🆝🆞🆟🆠🆡🆢🆣🆤🆥🆦🆧🆨🆩🆪🆫🆬"
        let content = BroadcastString("特集\(marks)⚿ABC")
        let font = BroadcastFont(size: 15, weight: .semibold)
        let symbol = try #require(font.symbol)
        let styled = font.styled(content)
        #expect(content.symbolRanges.count == marks.count)
        #expect(String(styled.characters) == content.value)
        let range = try #require(styled.range(of: marks))
        #expect(styled[range].font == symbol)
        let outside = try #require(styled.range(of: "⚿ABC"))
        #expect(styled[outside].font == nil)
        #expect(BroadcastString("天気予報☀️").symbolRanges.isEmpty)

        let bundled = try #require(SourceHanSansFont.shared)
        let system = SourceHanSansFont.systemFont(size: 15, weight: .semibold)
        let attributed = bundled.styled(NSAttributedString(string: marks), defaultFont: system)
        let line = CTLineCreateWithAttributedString(attributed)
        let runs = try #require(CTLineGetGlyphRuns(line) as? [CTRun])
        #expect(!runs.isEmpty)
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let actual = try #require(attributes[kCTFontAttributeName]) as! CTFont
            #expect((CTFontCopyPostScriptName(actual) as String).hasPrefix("SourceHanSans"))
        }
    }

    @Test @MainActor func broadcastMarksPreserveLinksAndOrdinaryEmoji() throws {
        let value = "🈑天気☀️㊙️🈚︎リンク"
        let url = try #require(URL(string: "https://example.com"))
        var linked = AttributedString(value)
        let link = try #require(linked.range(of: "リンク"))
        linked[link].link = url
        let font = BroadcastFont(size: 15, weight: .regular)
        let content = BroadcastString(value)
        let styled = font.styled(content, original: linked)
        #expect(String(styled.characters) == "🈑天気☀️㊙🈚リンク")
        #expect(content.withoutSymbolVariationSelectors == String(styled.characters))
        #if os(iOS)
            let native = BroadcastUIFont(size: 15, weight: .regular)
            let label = native.styled(content, color: .label)
            #expect(label.string == String(styled.characters))
            for mark in ["🈑", "㊙", "🈚"] {
                let location = (label.string as NSString).range(of: mark).location
                let font = try #require(
                    label.attribute(.font, at: location, effectiveRange: nil) as? UIFont)
                #expect(font.fontName.hasPrefix("SourceHanSans"))
            }
            let location = (label.string as NSString).range(of: "☀️").location
            #expect(
                label.attribute(.font, at: location, effectiveRange: nil) as? UIFont == native.base)
        #endif
        let range = try #require(styled.range(of: "リンク"))
        #expect(styled[range].link == url)
        let marks = try #require(styled.range(of: "㊙🈚"))
        #expect(styled[marks].font == font.symbol)
    }

    @Test func broadcastSearchExpandsAllLabelsWithoutChangingOtherText() {
        let glyphs = "🅊🄿🅌🅆🅋🈐🈑🈒🈓🅂🈔🈕🈖🅍🄱🄽🈗🈘🈙🈚🈛⚿🈜🈝🈞🈟🈠🈡🈢🈣🈤🈥🅎㊙🈀🆛🆜🆝🆞🆟🆠🆡🆢🆣🆤🆥🆦🆧🆨🆩🆪🆫🆬"
        let labels =
            "HV P SD W MV 手 字 双 デ S 二 多 解 SS B N 天 交 映 無 料 鍵 前 後 再 新 初 終 生 販 声 吹 PPV 秘 ほか "
            + "3D 2ndScr 2K 4K 8K 5.1 7.1 22.2 60P 120P d HC HDR Hi-Res Lossless SHV UHD VOD"
        #expect(
            glyphs.map(String.init).joined(separator: " ").replacingARIBGlyphsForSearch() == labels)
        for (glyph, label) in zip(glyphs, labels.split(separator: " ")) {
            #expect(String(label).aribSearchGlyphCandidates.contains(glyph))
            #expect(String(glyph).aribSearchGlyphCandidates.isEmpty)
        }
        #expect("DR放送".aribSearchGlyphCandidates.contains("🆧"))
        #expect("ニュース".aribSearchGlyphCandidates.isEmpty)
        #expect("☀️㊙️🈚︎🈛".replacingARIBGlyphsForSearch() == "☀️秘無料")
    }

    @Test @MainActor func serviceListSearchMatchesLabelsAndKeepsLiteralGlyphs() {
        #expect(ProgramSearchKeyword(" ４ｋhdr ").matches("映画🆞🆧"))
        #expect(ProgramSearchKeyword("無料").matches("🈚🈛放送"))
        #expect(ProgramSearchKeyword("🈑").matches("番組🈑"))
        #expect(!ProgramSearchKeyword("🈑").matches("文字"))
    }

    @Test func replacingARIBEnclosedGlyphsForDisplayMapsKnownBroadcastMarks() {
        let source = "🈑字幕🈔音声🆞🆧⚿㊙🈀🆬"

        let replaced = source.replacingARIBEnclosedGlyphsForDisplay()

        #expect(replaced == "[字]字幕[二]音声[4K][HDR][鍵]㊙🈀[VOD]")
    }

    @Test func replacingARIBEnclosedGlyphsForDisplayLeavesOtherCharactersUnchanged() {
        let source = "通常のタイトルとABC123"

        let replaced = source.replacingARIBEnclosedGlyphsForDisplay()

        #expect(replaced == source)
    }

    @Test func broadcastDisplaySegmentsSeparateEnclosedTokensFromPlainText() {
        let source = "番組🈑タイトル🆞"

        let segments = source.aribBroadcastDisplaySegments()

        #expect(segments.map(\.text) == ["番組", "字", "タイトル", "4K"])
        #expect(segments.map(\.isEnclosed) == [false, true, false, true])
    }

    @Test func programAndRecordedKeepRawValuesForNativeTextRendering() {
        let program = Program(
            id: "program",
            serverId: "server",
            eventId: 1,
            serviceId: 10,
            networkId: 20,
            startAt: Date(timeIntervalSince1970: 1_000),
            endAt: Date(timeIntervalSince1970: 1_060),
            duration: 60,
            name: "🈑番組🆞",
            desc: "🆧対応",
            extended: ["🈐": "🈑あり"],
            genres: [],
            updatedAt: nil
        )
        let record = Recorded(
            id: "record",
            name: "🈡録画🆬",
            desc: "🈚🈛ではない",
            extended: ["🈟": "🈞"],
            serviceName: "🈐チャンネル",
            startAt: nil,
            duration: nil,
            genres: [],
            variants: [],
            isRecording: false,
            hasThumbnail: false,
            serverId: "server"
        )

        #expect(program.name == "🈑番組🆞")
        #expect(program.desc == "🆧対応")
        #expect(program.extended?.map(\.key) == ["🈐"])
        #expect(program.extended?.map(\.value) == ["🈑あり"])

        #expect(record.name == "🈡録画🆬")
        #expect(record.desc == "🈚🈛ではない")
        #expect(record.serviceName == "🈐チャンネル")

        #expect(program.name.aribBroadcastDisplaySegments().map(\.text) == ["字", "番組", "4K"])
        #expect(
            program.name.aribBroadcastDisplaySegments().map(\.isEnclosed) == [true, false, true])
    }

    @Test func playableUsesRawValuesForNativeTextRendering() {
        let program = Program(
            id: "program",
            serverId: "server",
            eventId: 1,
            serviceId: 10,
            networkId: 20,
            startAt: Date(timeIntervalSince1970: 1_000),
            endAt: Date(timeIntervalSince1970: 1_060),
            duration: 60,
            name: "🈑番組🆞",
            desc: "🆧対応",
            extended: nil,
            genres: [],
            updatedAt: nil
        )
        let playable = Playable(
            streamURL: URL(string: "https://example.com/live.ts")!,
            source: .directURL(URL(string: "https://example.com/live.ts")!),
            program: program,
            service: TVService(
                id: "service",
                serviceId: 10,
                networkId: 20,
                transportStreamId: nil,
                name: "🈐サービス",
                type: .digitalTelevision,
                remoteControlKeyId: nil,
                hasLogoData: false,
                channel: nil,
                serverId: "server"
            )
        )

        #expect(playable.title == "🈑番組🆞")
        #expect(playable.subtitle == "🆧対応")
        #expect(playable.serviceName == "🈐サービス")

        #expect(playable.title.aribBroadcastDisplaySegments().map(\.text) == ["字", "番組", "4K"])
        #expect(playable.subtitle?.aribBroadcastDisplaySegments().map(\.text) == ["HDR", "対応"])
    }

    @Test func programGenreUsesSubGenreForShortDisplayName() {
        let genre = ProgramGenre(lv1: 0x0, lv2: 0x1)

        #expect(genre.majorDisplayName == "ニュース・報道")
        #expect(genre.subDisplayName == "天気")
        #expect(genre.displayName == "ニュース・報道 / 天気")
    }

    @Test func programGenreFallsBackToMajorDisplayName() {
        let genre = ProgramGenre(lv1: 0xE, lv2: 0x2)

        #expect(genre.majorDisplayName == "拡張")
        #expect(genre.subDisplayName == nil)
        #expect(genre.displayName == "拡張")
    }

    @Test func programGenreCanResolveCodesFromNames() {
        #expect(ProgramGenre.level1(for: "福祉") == 0xB)
        #expect(ProgramGenre.level2(for: "文字(字幕)", in: 0xB) == 0x5)
        #expect(ProgramGenre.level2(for: "", in: 0xB) == nil)
        #expect(ProgramGenre.level2(for: "存在しない分類", in: 0xB) == nil)
    }

    @Test func playableProgramOverrideReplacesExtendedEntries() {
        let base = Program(
            id: "program",
            serverId: "server",
            eventId: 1,
            serviceId: 10,
            networkId: 20,
            startAt: Date(timeIntervalSince1970: 1_000),
            endAt: Date(timeIntervalSince1970: 1_060),
            duration: 60,
            name: "旧番組",
            desc: "旧説明",
            extended: ["old": "前番組", "stale": "残ってはいけない"],
            genres: [],
            updatedAt: nil
        )
        let override = PlayableProgramOverride(
            name: "新番組",
            extended: ["new": "新番組の詳細"]
        )

        let applied = override.applying(to: base)

        #expect(applied.name == "新番組")
        #expect(applied.extended == OrderedDictionary(uniqueKeysWithValues: [("new", "新番組の詳細")]))
    }

    @Test func playableProgramOverrideCanClearExtendedEntries() {
        let base = Program(
            id: "program",
            serverId: "server",
            eventId: 1,
            serviceId: 10,
            networkId: 20,
            startAt: Date(timeIntervalSince1970: 1_000),
            endAt: Date(timeIntervalSince1970: 1_060),
            duration: 60,
            name: "旧番組",
            desc: "旧説明",
            extended: ["old": "前番組"],
            genres: [],
            updatedAt: nil
        )
        let override = PlayableProgramOverride(
            name: "新番組",
            extended: [:]
        )

        let applied = override.applying(to: base)

        #expect(applied.extended == OrderedDictionary<String, String>())
    }

    #if os(iOS)
        @Test @MainActor func programGuideDrawsTitleInShortSlot() async throws {
            func render(_ title: String, minutes: Int) async throws -> Data {
                let start = Date(timeIntervalSince1970: 0)
                let duration = TimeInterval(minutes * 60)
                let height = CGFloat(minutes) * 2.5
                let program = Program(
                    id: "short", serverId: "server", eventId: 1, serviceId: 10, networkId: 20,
                    startAt: start, endAt: start.addingTimeInterval(duration), duration: duration,
                    name: title, desc: nil, extended: nil, genres: [], updatedAt: nil
                )
                let cell = ProgramGuideCell(
                    rect: CGRect(x: 4, y: 0, width: 212, height: height),
                    label: ProgramGuideLabel(program: program), background: .white, border: .white)
                let input = ProgramGuideColumnImage.Input(
                    cells: [cell], size: CGSize(width: 220, height: height), top: 0,
                    minuteHeight: 2.5, scale: 2, colorScheme: .light, titleSize: 15,
                    descriptionSize: 11, minimumHeightForTimeRange: 68,
                    minimumHeightForDescription: 88)
                let image = await ProgramGuideColumnRenderer(input: input).render()
                return try #require(image?.pngData())
            }

            // 短い番組と上下の余白が付く境界で、タイトルが描画されることを確認する。
            for minutes in [5, 13, 14, 15] {
                let news = try await render("ニュース🈑", minutes: minutes)
                let weather = try await render("天気予報", minutes: minutes)
                #expect(news != weather, "\(minutes)分枠")
            }
        }
    #endif

    @Test @MainActor func programChannelColumnEqualityDetectsProgramChanges() {
        func makeProgram(id: String) -> Program {
            Program(
                id: id,
                serverId: "server",
                eventId: 1,
                serviceId: 10,
                networkId: 20,
                startAt: Date(timeIntervalSince1970: 1_000),
                endAt: Date(timeIntervalSince1970: 1_060),
                duration: 60,
                name: id,
                desc: nil,
                extended: nil,
                genres: [],
                updatedAt: nil
            )
        }

        let timelineStart = Date(timeIntervalSince1970: 900)
        let timelineEnd = Date(timeIntervalSince1970: 1_200)
        let service = TVService(
            id: "20-10", serviceId: 10, networkId: 20, transportStreamId: nil, name: "テスト局",
            type: .digitalTelevision, remoteControlKeyId: nil, hasLogoData: false,
            channel: nil, serverId: "server")
        let first = ProgramChannelColumnView(
            channel: GuideChannel(
                id: "20-10", service: service, programs: [makeProgram(id: "first")]),
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 1,
            width: 200,
            totalHeight: 300,
            visibleRange: ProgramGuideVisibleRange(
                start: timelineStart,
                end: timelineEnd
            ),
            onProgramTapped: { _, _ in }
        )
        let second = ProgramChannelColumnView(
            channel: GuideChannel(
                id: "20-10", service: service, programs: [makeProgram(id: "second")]),
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 1,
            width: 200,
            totalHeight: 300,
            visibleRange: ProgramGuideVisibleRange(
                start: timelineStart,
                end: timelineEnd
            ),
            onProgramTapped: { _, _ in }
        )

        #expect(first != second)
    }

    @MainActor
    @Test func programGuideKeepsOnlyNearbyColumnsWhileScrolling() {
        let start = Date(timeIntervalSince1970: 0)
        let model = ProgramGuideViewportModel(
            visibleRange: ProgramGuideVisibleRange(
                start: start, end: start.addingTimeInterval(3600))
        )
        func columns(_ count: Int, width: CGFloat = 357) -> Range<Int> {
            model.renderedColumns(channelCount: count, viewportWidth: width, columnWidth: 220)
        }

        model.updateHorizontalOffset(-35, columnWidth: 220)
        #expect(columns(107) == 0..<3)
        model.updateHorizontalOffset(4400, columnWidth: 220)
        #expect(columns(107) == 19..<23)
        model.updateHorizontalOffset(4509, columnWidth: 220)
        #expect(model.horizontalOffset == 4509)
        #expect(columns(107) == 19..<23)
        model.updateHorizontalOffset(4510, columnWidth: 220)
        #expect(columns(107) == 20..<24)
        #expect(columns(107, width: 850) == 20..<26)

        model.updateHorizontalOffset(23183, columnWidth: 220)
        #expect(columns(107) == 104..<107)
        #expect(columns(5) == 2..<5)
        #expect(columns(1) == 0..<1)
        #expect(columns(0).isEmpty)
    }

    @Test func programGuideVisibleRangeUsesBufferedQuantizedWindow() {
        let timelineStart = Date(timeIntervalSince1970: 0)
        let timelineEnd = timelineStart.addingTimeInterval(24 * 60 * 60)

        let range = ProgramGuideVisibleRange.make(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: 300 * 2.5,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )

        #if os(macOS)
            #expect(range.start == timelineStart.addingTimeInterval(240 * 60))
        #else
            #expect(range.start == timelineStart.addingTimeInterval(180 * 60))
        #endif
        #expect(range.end == timelineStart.addingTimeInterval(600 * 60))
    }

    @Test func programGuideVisibleRangeClampsToTimelineBounds() {
        let timelineStart = Date(timeIntervalSince1970: 0)
        let timelineEnd = timelineStart.addingTimeInterval(24 * 60 * 60)

        let topRange = ProgramGuideVisibleRange.make(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: 0,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )
        let bottomRange = ProgramGuideVisibleRange.make(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: 10_000,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )

        #expect(topRange.start == timelineStart)
        #expect(bottomRange.end == timelineEnd)
    }

    @Test func programGuideVisibleRangeTestsProgramIntersection() {
        let timelineStart = Date(timeIntervalSince1970: 0)
        let timelineEnd = timelineStart.addingTimeInterval(24 * 60 * 60)
        let range = ProgramGuideVisibleRange(
            start: timelineStart.addingTimeInterval(60 * 60),
            end: timelineStart.addingTimeInterval(120 * 60)
        )

        #expect(
            range.intersects(
                programStart: timelineStart.addingTimeInterval(90 * 60),
                programEnd: timelineStart.addingTimeInterval(150 * 60),
                timelineEnd: timelineEnd
            )
        )
        #expect(
            !range.intersects(
                programStart: timelineStart.addingTimeInterval(120 * 60),
                programEnd: timelineStart.addingTimeInterval(150 * 60),
                timelineEnd: timelineEnd
            )
        )
        #expect(
            range.intersects(
                programStart: timelineStart.addingTimeInterval(90 * 60),
                programEnd: timelineStart.addingTimeInterval(90 * 60),
                timelineEnd: timelineEnd
            )
        )
    }

    @Test func programGuideVisibleRangeDoesNotRefreshDuringSmallScrolls() {
        let timelineStart = Date(timeIntervalSince1970: 0)
        let timelineEnd = timelineStart.addingTimeInterval(24 * 60 * 60)
        let initialRange = ProgramGuideVisibleRange.make(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: 0,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )
        let needsRefresh = initialRange.needsRefresh(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: 30 * 2.5,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )

        #expect(!needsRefresh)
    }

    @Test @MainActor func programGuideVisibleRangeRefreshesBeforeBottomIsExposed() {
        let start = Date(timeIntervalSince1970: 0)
        let end = start.addingTimeInterval(24 * 60 * 60)
        let initial = ProgramGuideVisibleRange.make(
            timelineStart: start, timelineEnd: end, minuteHeight: 2.5,
            verticalScrollOffset: 0, viewportHeight: 320, sectionHeaderHeight: 52
        )
        let model = ProgramGuideViewportModel(visibleRange: initial)

        // 現在の描画範囲を8pt超える位置までスクロールする。
        let initialBottom = initial.end.timeIntervalSince(start) / 60 * 2.5
        let offset = initialBottom + 8 - (320 - 52)
        model.updateVerticalOffset(
            offset, timelineStart: start, timelineEnd: end, minuteHeight: 2.5,
            viewportHeight: 320, sectionHeaderHeight: 52
        )
        #if os(macOS)
            #expect(initial.end == start.addingTimeInterval(240 * 60))
            #expect(model.visibleRange.end == start.addingTimeInterval(360 * 60))
        #else
            #expect(initial.end == start.addingTimeInterval(180 * 60))
            #expect(model.visibleRange.end == start.addingTimeInterval(240 * 60))
        #endif
    }

    @Test func programGuideVisibleRangeRefreshesNearBufferEdge() {
        let timelineStart = Date(timeIntervalSince1970: 0)
        let timelineEnd = timelineStart.addingTimeInterval(24 * 60 * 60)
        let initialRange = ProgramGuideVisibleRange.make(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: 0,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )
        let verticalScrollOffset = 190 * 2.5
        let needsRefresh = initialRange.needsRefresh(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: verticalScrollOffset,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )
        let refreshedRange = ProgramGuideVisibleRange.make(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: 2.5,
            verticalScrollOffset: verticalScrollOffset,
            viewportHeight: 552,
            sectionHeaderHeight: 52
        )

        #expect(needsRefresh)
        #expect(refreshedRange != initialRange)
        #if os(macOS)
            #expect(refreshedRange.end == timelineStart.addingTimeInterval(480 * 60))
        #else
            #expect(refreshedRange.end == timelineStart.addingTimeInterval(510 * 60))
        #endif
    }
}
