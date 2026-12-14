//
//  HighlightString.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 5/6/25.
//

import UIKit

public extension NSAttributedString.Key {
    /// Text at this fraction of the row's text size (Android's RelativeSizeSpan): the "[אמן]" answers and choruses are 0.7.
    static let siddurRelativeSize = NSAttributedString.Key("siddurRelativeSize")
    /// Text in the bold of the row's font (Android's StyleSpan(BOLD)), such as the first letter of each stanza.
    static let siddurBold = NSAttributedString.Key("siddurBold")
}

/// A row of the siddur, as Android's HighlightString: its text (with any styled parts), what kind of row it is, and how it is laid out.
public struct HighlightString: Identifiable, Hashable {

    public enum StringType {
        case standard
        case category
        /// Closed until tapped: shows "▲ summary", and "▼ summary" with the text when opened
        case info
        /// Info that starts open
        case inverseInfo
        case instruction
    }

    /// A song the Sefer Torah writes in its own layout, shown that way when the screen is wide enough
    public enum TorahSong {
        case none
        case haazinu
        case azYashir
    }

    public enum ImageAttachment {
        case none
        case menorah
        case compass
    }

    public let id = UUID()
    /// The text, with any parts in a smaller size (.siddurRelativeSize), bold (.siddurBold) or another color (.foregroundColor). The row
    /// gives the font, its size and the text color.
    var content: NSAttributedString
    /// The text without its styles. Setting it drops them.
    var string: String {
        get { content.string }
        set { content = NSAttributedString(string: newValue) }
    }
    /// For info rows: the line shown when closed
    var summary: String?
    var type: StringType = .standard
    var shouldBeHighlighted: Bool
    /// How many of each paragraph's first words are big (0: none). Paragraphs are split by a blank line.
    var bigWordsStart = 0
    var torahSong: TorahSong = .none
    var imageAttachment: ImageAttachment = .none
    /// Said only with a minyan (Kaddish, Barchu, Kedusha, the repetition, the Torah reading, ...): hidden when praying alone.
    var needsMinyan = false
    /// Said only when praying alone (in place of a part that needs a minyan): hidden with a minyan.
    var onlyAlone = false

    var isCategory: Bool { type == .category }
    var isInfo: Bool { type == .info || type == .inverseInfo }
    var isInstruction: Bool { type == .instruction }
    var isMenorah: Bool { imageAttachment == .menorah }
    var isCompass: Bool { imageAttachment == .compass }

    init(_ string: String, shouldBeHighlighted: Bool = false, isCategory: Bool = false, isInstruction: Bool = false, isMenorah: Bool = false, isCompass: Bool = false) {
        self.init(attributed: NSAttributedString(string: string), shouldBeHighlighted: shouldBeHighlighted)
        if isCategory { type = .category }
        if isInstruction { type = .instruction }
        if isMenorah { imageAttachment = .menorah }
        if isCompass { imageAttachment = .compass }
    }

    init(attributed content: NSAttributedString, shouldBeHighlighted: Bool = false) {
        self.content = content
        self.shouldBeHighlighted = shouldBeHighlighted
    }

    private func with(_ change: (inout HighlightString) -> Void) -> HighlightString {
        var copy = self
        change(&copy)
        return copy
    }

    func setShouldBeHighlighted(_ highlighted: Bool) -> HighlightString { with { $0.shouldBeHighlighted = highlighted } }
    func setType(_ type: StringType) -> HighlightString { with { $0.type = type } }
    func setIsCategory(_ isCategory: Bool) -> HighlightString { with { $0.type = isCategory ? .category : .standard } }
    func setIsInstruction(_ isInstruction: Bool) -> HighlightString { with { $0.type = isInstruction ? .instruction : .standard } }
    func setSummary(_ summary: String?) -> HighlightString { with { $0.summary = summary } }
    func setBigWordsStart(_ count: Int) -> HighlightString { with { $0.bigWordsStart = count } }
    func setTorahSong(_ song: TorahSong) -> HighlightString { with { $0.torahSong = song } }
    func setImageAttachment(_ image: ImageAttachment) -> HighlightString { with { $0.imageAttachment = image } }
    func setIsMenorah(_ isMenorah: Bool) -> HighlightString { with { $0.imageAttachment = isMenorah ? .menorah : .none } }
    func setIsCompass(_ isCompass: Bool) -> HighlightString { with { $0.imageAttachment = isCompass ? .compass : .none } }
    func setNeedsMinyan(_ needsMinyan: Bool) -> HighlightString { with { $0.needsMinyan = needsMinyan } }
    func setOnlyAlone(_ onlyAlone: Bool) -> HighlightString { with { $0.onlyAlone = onlyAlone } }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(string)
    }

    public static func == (lhs: HighlightString, rhs: HighlightString) -> Bool {
        lhs.id == rhs.id && lhs.content == rhs.content && lhs.summary == rhs.summary && lhs.type == rhs.type
            && lhs.shouldBeHighlighted == rhs.shouldBeHighlighted && lhs.imageAttachment == rhs.imageAttachment
    }
}

/// Android's SiddurKahalStringBuilder: builds a row's text with its smaller, bold and colored parts.
final class SiddurKahalStringBuilder {
    private(set) var text = NSMutableAttributedString()

    var length: Int { text.length }

    @discardableResult func append(_ s: String) -> Self {
        text.append(NSAttributedString(string: s))
        return self
    }

    @discardableResult func append(_ s: NSAttributedString) -> Self {
        text.append(s)
        return self
    }

    /// At 0.7 of the text size, as the congregation's answers are
    @discardableResult func appendSmallText(_ s: String) -> Self {
        text.append(NSAttributedString(string: s, attributes: [.siddurRelativeSize: CGFloat(0.7)]))
        return self
    }

    @discardableResult func appendColorText(_ s: String, _ color: UIColor) -> Self {
        text.append(NSAttributedString(string: s, attributes: [.foregroundColor: color]))
        return self
    }

    @discardableResult func appendAmen() -> Self { appendSmallText(" [אָמֵן] ") }

    @discardableResult func addRepeatedKahalChorusSmallText(inBetween: String = "\n", stanzas: [String], chorus: String, stanzaPrefix: String = "") -> Self {
        for (index, stanza) in stanzas.enumerated() {
            append(stanzaPrefix)
            append(stanza)
            appendSmallText(chorus)
            if !inBetween.isEmpty && index < stanzas.count - 1 {
                append(inBetween)
            }
        }
        return self
    }

    @discardableResult func addRepeatedKahalChorusSmallText(inline: Bool, stanzas: [String], chorus: String, stanzaPrefix: String = "") -> Self {
        addRepeatedKahalChorusSmallText(inBetween: inline ? "" : "\n", stanzas: stanzas, chorus: chorus, stanzaPrefix: stanzaPrefix)
    }

    /// Each stanza with its first Hebrew letter (and its marks) in bold; [smallSeparator] puts what is between them in small text.
    @discardableResult func addBoldFirstLetterOfStanza(inBetween: String = "\n", stanzas: [String], stanzaPrefix: String = "", smallSeparator: Bool = false) -> Self {
        let letter = try! NSRegularExpression(pattern: "[\u{05D0}-\u{05EA}][\u{0591}-\u{05C7}]*")
        for (index, stanza) in stanzas.enumerated() {
            let full = stanzaPrefix + stanza
            let ns = full as NSString
            if let match = letter.firstMatch(in: full, range: NSRange(location: 0, length: ns.length)) {
                append(ns.substring(to: match.range.location))
                text.append(NSAttributedString(string: ns.substring(with: match.range), attributes: [.siddurBold: true]))
                append(ns.substring(from: match.range.location + match.range.length))
            } else {
                append(full)
            }
            if !inBetween.isEmpty && index < stanzas.count - 1 {
                smallSeparator ? appendSmallText(inBetween) : append(inBetween)
            }
        }
        return self
    }

    @discardableResult func addBoldFirstLetterOfStanza(inline: Bool, stanzas: [String], stanzaPrefix: String = "") -> Self {
        addBoldFirstLetterOfStanza(inBetween: inline ? "" : "\n", stanzas: stanzas, stanzaPrefix: stanzaPrefix)
    }

    @discardableResult func addBoldFirstLetterOfStanzaForKahal(inBetween: String = "\n", stanzas: [String], stanzaPrefix: String = "") -> Self {
        addBoldFirstLetterOfStanza(inBetween: inBetween, stanzas: stanzas, stanzaPrefix: stanzaPrefix, smallSeparator: true)
    }

    @discardableResult func delete(_ start: Int, _ end: Int) -> Self {
        text.deleteCharacters(in: NSRange(location: start, length: end - start))
        return self
    }

    /// A copy of the text so far (Android's clone().build())
    func build() -> NSAttributedString { NSAttributedString(attributedString: text) }

    func clear() { text = NSMutableAttributedString() }
}
