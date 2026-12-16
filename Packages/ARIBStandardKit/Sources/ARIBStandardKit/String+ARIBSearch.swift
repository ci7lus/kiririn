import Foundation

extension String {
    private static let aribSearchLabels: [Unicode.Scalar: String] = {
        var labels: [Unicode.Scalar: String] = ["㊙": "秘", "🈀": "ほか"]
        for (glyph, label) in aribEnclosedGlyphLabels {
            labels[glyph.unicodeScalars.first!] = label
        }
        return labels
    }()

    public static let aribBroadcastGlyphs = CharacterSet(
        charactersIn: String(UnicodeScalarView(aribSearchLabels.keys)))

    public var containsARIBSearchGlyph: Bool {
        rangeOfCharacter(from: Self.aribBroadcastGlyphs) != nil
    }

    /// 検索語の一部または全体に一致し得る記号に絞る。記号を直接入力した場合は変換しない。
    public var aribSearchGlyphCandidates: String {
        guard !isEmpty, !containsARIBSearchGlyph else { return "" }
        let query = lowercased()
        let candidates = Self.aribSearchLabels.compactMap { glyph, label -> Unicode.Scalar? in
            let text = label.lowercased()
            if query.contains(text) || text.contains(query) { return glyph }
            // 「DR放送」で「🆧放送」を検索する場合など、記号の途中で検索語が始まるか終わる。
            for length in 1..<text.count {
                if query.hasPrefix(text.suffix(length)) || query.hasSuffix(text.prefix(length)) {
                    return glyph
                }
            }
            return nil
        }
        return String(UnicodeScalarView(candidates))
    }

    /// 放送記号だけを括弧なしの文字列に置き換え、記号に付いた異体字セレクタを除く。
    public func replacingARIBGlyphsForSearch() -> String {
        guard containsARIBSearchGlyph else { return self }

        var result = ""
        var replacedGlyph = false
        for scalar in unicodeScalars {
            if let label = Self.aribSearchLabels[scalar] {
                result += label
                replacedGlyph = true
            } else {
                if !replacedGlyph || (scalar != "\u{FE0E}" && scalar != "\u{FE0F}") {
                    result.unicodeScalars.append(scalar)
                }
                replacedGlyph = false
            }
        }
        return result
    }
}
