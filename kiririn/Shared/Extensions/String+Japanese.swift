import ARIBStandardKit
import Foundation

extension String {
    /// 日本語検索向けに正規化する（大文字小文字・全角半角・アクセント記号を無視）
    func normalizedForJapaneseSearch() -> String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "ja_JP"))
    }
}

struct ProgramSearchKeyword {
    private let text: String
    private let expandsGlyphs: Bool

    var isEmpty: Bool { text.isEmpty }

    init(_ query: String) {
        text = query.normalizedForJapaneseSearch()
        expandsGlyphs = !query.containsARIBSearchGlyph
    }

    func matches(_ candidate: String) -> Bool {
        let value = expandsGlyphs ? candidate.replacingARIBGlyphsForSearch() : candidate
        return value.normalizedForJapaneseSearch().contains(text)
    }
}
