//
//  TorahSongLayout.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Ha'azinu and Az Yashir laid out as they are written in a Sefer Torah, when the screen is wide enough for it (Android's
//  TorahSongText):
//
//  - Ha'azinu (Rambam, Hilchot Sefer Torah 8:4): 70 lines, each in two halves with a space between them, so the song stands in two
//    columns.
//  - Az Yashir (Rambam there; Masechet Soferim 12): "a half brick over a whole brick". After the first line, lines with text at the
//    sides and in the middle take turns with lines of two halves, so text always faces a space. The siddur's extra "ה' ימלך" and
//    "ה' מלכותה קאים" stand as a line of their own after it, and "כי בא סוס פרעה", which is not part of the song, follows as a plain
//    paragraph.
//
//  It stays one text, so selecting and copying work as in any paragraph: each scroll line is a paragraph of its own, the space
//  between its parts is one space character widened with kern (the first line, which fills the width, widens the spaces between its
//  words the same way). When a line does not fit, the caller shows the song as a normal paragraph with big first words.
//

import UIKit

/// How a line of a song is laid out.
enum LineKind {
    /// One part across the whole line (Az Yashir's first line).
    case full
    /// Ha'azinu: two halves, each filling its column.
    case columns
    /// Az Yashir: two halves with a space in the middle, under the text of the lines around it.
    case odd
    /// Az Yashir: a word at each side and text in the middle (a count of 0 leaves that place empty).
    case even
    /// Text that is not part of the scroll's layout (the siddur's additions): a centered paragraph.
    case plain
    /// Text after the song ("כי בא סוס פרעה"): a normal paragraph, wrapping as it needs.
    case paragraph
}

/// A line of a song, and how many words are in each of its parts (from right to left).
struct SongLine {
    let kind: LineKind
    let counts: [Int]

    init(_ kind: LineKind, _ counts: Int...) {
        self.kind = kind
        self.counts = counts
    }
}

private let maqaf: Character = "\u{05BE}"

/// Java's \s: the ASCII white space characters.
private let songSpaces: Set<Character> = [" ", "\t", "\n", "\u{0B}", "\u{0C}", "\r"]

/// The song's words: split at spaces, and after a maqaf, as a scroll can start a line after one ("כְּמוֹ־ | אָבֶן").
func songWords(_ text: String) -> [String] {
    // as the regex [^\s־]+־? : a maqaf ends a word, and one with no letters before it is not a word
    var words: [String] = []
    var word = ""
    for character in text {
        if songSpaces.contains(character) {
            if !word.isEmpty { words.append(word) }
            word = ""
        } else if character == maqaf {
            if !word.isEmpty { words.append(word + String(maqaf)) }
            word = ""
        } else {
            word.append(character)
        }
    }
    if !word.isEmpty { words.append(word) }
    return words
}

private func columns(_ counts: Int...) -> [SongLine] {
    stride(from: 0, to: counts.count, by: 2).map { SongLine(.columns, counts[$0], counts[$0 + 1]) }
}

/// Ha'azinu, as the siddur has it: the words in each half of the 70 lines.
let haazinuLines: [SongLine] = columns(
    3, 4, 3, 3, 3, 3, 4, 3, 3, 4, 4, 3, 5, 3, 3, 4, 4, 3, 3, 4,
    3, 3, 3, 3, 3, 3, 4, 3, 3, 3, 2, 3, 3, 3, 3, 3, 3, 4, 4, 3,
    3, 3, 4, 4, 3, 4, 4, 3, 3, 3, 3, 2, 2, 4, 3, 3, 3, 3, 3, 3,
    3, 4, 3, 4, 4, 4, 2, 4, 3, 4, 4, 3, 3, 3, 3, 4, 2, 4, 4, 3,
    2, 4, 4, 2, 3, 4, 3, 4, 5, 5, 3, 4, 2, 4, 3, 5, 2, 4, 2, 4,
    2, 3, 3, 3, 3, 4, 2, 3, 3, 4, 3, 4, 3, 5, 3, 3, 3, 4, 3, 2,
    3, 6, 3, 3, 3, 3, 5, 4, 4, 3, 3, 2, 3, 3, 3, 3, 3, 4, 3, 3
)

/// Az Yashir, as the siddur has it (with its "(הפסק)", and its additions after "ה' ימלך לעלם ועד").
let azYashirLines: [SongLine] = [
    SongLine(.full, 10),
    SongLine(.even, 1, 5, 1),
    SongLine(.odd, 3, 5),
    SongLine(.even, 1, 3, 1),
    SongLine(.odd, 2, 4),
    SongLine(.even, 1, 5, 1),
    SongLine(.odd, 4, 5),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 3, 3),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 3, 3),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 5, 1),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 3, 4),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 3, 3),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 4, 4),
    SongLine(.even, 1, 3, 1),
    SongLine(.odd, 3, 3),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 3, 3),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 3, 4),
    SongLine(.even, 1, 4, 1),
    SongLine(.odd, 3, 3),
    SongLine(.even, 1, 5, 0),
    SongLine(.plain, 11),
    SongLine(.paragraph, 19),
]

extension HighlightString.TorahSong {
    var lines: [SongLine]? {
        switch self {
        case .haazinu: return haazinuLines
        case .azYashir: return azYashirLines
        case .none: return nil
        }
    }
}

/// The song in its scroll layout: its text, and the width to show it in (centered in the row, so on a wide screen the song stays
/// together in the middle).
struct TorahSongLayout {
    let text: NSAttributedString
    let width: CGFloat
}

/// The song's words and the natural width of each part of each line, measured at [TorahSongLayouter.referenceSize].
final class SongMetrics {
    let lines: [SongLine]
    let bigWordCount: Int
    let referenceSize: CGFloat
    /// Each line's parts: their words, and their widths
    let parts: [[(words: [String], width: CGFloat)]]
    /// The index in the song of each line's first word
    let firstWord: [Int]
    let spaceWidth: CGFloat

    init(lines: [SongLine], bigWordCount: Int, referenceSize: CGFloat, parts: [[(words: [String], width: CGFloat)]], firstWord: [Int], spaceWidth: CGFloat) {
        self.lines = lines
        self.bigWordCount = bigWordCount
        self.referenceSize = referenceSize
        self.parts = parts
        self.firstWord = firstWord
        self.spaceWidth = spaceWidth
    }
}

enum TorahSongLayouter {

    /// The text size the song is measured at; widths at other sizes are in proportion.
    static let referenceSize: CGFloat = 100

    /// A song's metrics, or nil when its text is not the one the lines were counted on (cached too, so it is not split again).
    private final class Entry {
        let metrics: SongMetrics?
        init(_ metrics: SongMetrics?) { self.metrics = metrics }
    }

    /// Measured once per font: the widths at any text size follow from them, so resizing and pinching only do arithmetic.
    private static let cache = NSCache<NSString, Entry>()

    /// [text] is the row's resolved text (fonts, color, paragraph style already applied); nil when the song doesn't fit [maxWidth] or
    /// the text isn't the one the lines were counted on.
    static func layout(text: NSAttributedString, song: HighlightString.TorahSong, bigWordCount: Int, maxWidth: CGFloat) -> TorahSongLayout? {
        guard let lines = song.lines, text.length > 0, let font = text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont else { return nil }
        let color = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor ?? .label
        let paragraph = (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        // the lines start where the text does, and are not stretched: their spaces already place their parts
        paragraph.alignment = .natural
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.hyphenationFactor = 0

        let key = "\(song)|\(bigWordCount)|\(font.fontName)|\(text.string)" as NSString
        let entry: Entry
        if let cached = cache.object(forKey: key) {
            entry = cached
        } else {
            entry = Entry(measureSong(text: text.string, lines: lines, bigWordCount: bigWordCount, referenceFont: font.withSize(referenceSize)))
            cache.setObject(entry, forKey: key)
        }
        guard let metrics = entry.metrics else { return nil }
        return layOutSong(metrics, font: font, color: color, paragraph: paragraph, maxWidth: maxWidth)
    }

    /// Measures the song, or returns nil when the text is not the one the lines were counted on.
    static func measureSong(text: String, lines: [SongLine], bigWordCount: Int, referenceFont: UIFont) -> SongMetrics? {
        let words = songWords(text)
        guard words.count == lines.reduce(0, { $0 + $1.counts.reduce(0, +) }) else { return nil }
        let attributes: [NSAttributedString.Key: Any] = [.font: referenceFont]
        let bigAttributes: [NSAttributedString.Key: Any] = [.font: referenceFont.withSize(referenceFont.pointSize * bigWordsScale)]
        func widthOf(_ s: NSAttributedString) -> CGFloat {
            s.length == 0 ? 0 : CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(s), nil, nil, nil))
        }
        var next = 0
        var firstWord: [Int] = []
        let parts: [[(words: [String], width: CGFloat)]] = lines.map { line in
            firstWord.append(next)
            return line.counts.map { count in
                let first = next
                next += count
                let partWords = Array(words[first..<next])
                let s = NSMutableAttributedString()
                appendWords(partWords, firstIndex: first, bigWordCount: bigWordCount, to: s, attributes: attributes, bigAttributes: bigAttributes, stretch: nil)
                return (partWords, widthOf(s))
            }
        }
        return SongMetrics(lines: lines, bigWordCount: bigWordCount, referenceSize: referenceFont.pointSize, parts: parts, firstWord: firstWord,
                           spaceWidth: widthOf(NSAttributedString(string: " ", attributes: attributes)))
    }

    /// Appends [words] (the first of them the song's word [firstIndex]), the big first words big, with [stretch] appending the space
    /// between them (a plain space when nil).
    private static func appendWords(_ words: [String], firstIndex: Int, bigWordCount: Int, to s: NSMutableAttributedString,
                                    attributes: [NSAttributedString.Key: Any], bigAttributes: [NSAttributedString.Key: Any], stretch: (() -> Void)?) {
        for (i, word) in words.enumerated() {
            if i > 0 && words[i - 1].last != maqaf {
                if let stretch = stretch {
                    stretch()
                } else {
                    s.append(NSAttributedString(string: " ", attributes: attributes))
                }
            }
            s.append(NSAttributedString(string: word, attributes: firstIndex + i < bigWordCount ? bigAttributes : attributes))
        }
    }

    /// A part of a line: its words, its natural width, and where it goes.
    private struct Part {
        var words: [String]
        var natural: CGFloat
        var start: CGFloat
        var width: CGFloat
        var justify = false
        var atEnd = false
    }

    /// Lays the song out in [maxWidth] points in [font], or returns nil when it does not fit. The layout is no wider than it needs to
    /// be, so on a wide screen the song stays together in the middle.
    static func layOutSong(_ metrics: SongMetrics, font: UIFont, color: UIColor, paragraph: NSParagraphStyle, maxWidth: CGFloat) -> TorahSongLayout? {
        let fontSize = font.pointSize
        let scale = fontSize / metrics.referenceSize
        let lines = metrics.lines
        let parts = metrics.parts.map { line in line.map { (words: $0.words, width: $0.width * scale) } }
        let spaceWidth = metrics.spaceWidth * scale

        let gap = 1.5 * fontSize
        // The width the layout needs, from its widest parts
        func widest(_ kind: LineKind, _ part: Int) -> CGFloat {
            lines.indices.filter { lines[$0].kind == kind }.map { parts[$0][part].width }.max() ?? 0
        }
        let column = max(widest(.columns, 0), widest(.columns, 1))
        let columnsNeed = column > 0 ? 2 * column + 2 * gap : 0
        // Az Yashir: the middle text of the lines with three parts stands over the space in the middle of the lines with two
        let middle = widest(.even, 1)
        let half = max(max(widest(.odd, 0), widest(.odd, 1)), max(widest(.even, 0), widest(.even, 2)) + gap)
        let bricksNeed = middle > 0 ? middle + 2 * half : 0
        let fullNeed = widest(.full, 0)
        // The lines are built this wide; the text gets 1% more, as widths scaled from another size can be a little off, and so
        // rounding never pushes a word onto a line of its own
        let inner = max(max(columnsNeed, bricksNeed), fullNeed).rounded(.up)
        let width = (inner * 1.01).rounded(.up) + 2
        if width > maxWidth { return nil }
        let m = middle > 0 ? inner - 2 * half : 0
        let h = half

        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        var bigAttributes = attributes
        bigAttributes[.font] = font.withSize(fontSize * bigWordsScale)
        let styled = NSMutableAttributedString()
        // The space before a part, or between the words of a stretched one, [points] wider than a space (as kern, which widens the
        // space by that much)
        func wider(_ points: CGFloat) {
            var spaceAttributes = attributes
            if points >= 0.001 * fontSize { spaceAttributes[.kern] = points }
            styled.append(NSAttributedString(string: " ", attributes: spaceAttributes))
        }

        var fits = true
        var lineRanges: [NSRange] = []
        for (li, line) in lines.enumerated() {
            if li > 0 { styled.append(NSAttributedString(string: "\n", attributes: attributes)) }
            let lineStart = styled.length
            let p = parts[li]
            func part(_ i: Int, _ start: CGFloat, _ width: CGFloat, justify: Bool = false, atEnd: Bool = false) -> Part {
                Part(words: p[i].words, natural: p[i].width, start: start, width: width, justify: justify, atEnd: atEnd)
            }
            let lineParts: [Part]
            switch line.kind {
            case .full: lineParts = [part(0, 0, inner, justify: true)]
            case .plain: lineParts = [part(0, max(0, (inner - p[0].width) / 2), p[0].width)]
            case .columns: lineParts = [part(0, 0, column), part(1, inner - column, column)]
            case .odd: lineParts = [part(0, 0, h), part(1, h + m, h, atEnd: true)]
            case .even: lineParts = [part(0, 0, h), part(1, h + (m - p[1].width) / 2, p[1].width), part(2, h + m, h, atEnd: true)]
            case .paragraph: lineParts = [part(0, 0, inner)]
            }
            var x: CGFloat = 0
            var wordIndex = metrics.firstWord[li]
            for part in lineParts {
                let first = wordIndex
                wordIndex += part.words.count
                if part.words.isEmpty { continue }
                let spaces = part.words.dropLast().filter { $0.last != maqaf }.count
                let stretch = part.justify && spaces > 0 ? max(0, (part.width - part.natural) / CGFloat(spaces)) : 0
                let partWidth = part.natural + stretch * CGFloat(spaces)
                let at = part.atEnd ? part.start + part.width - partWidth : part.start
                if x > 0 && at - x < spaceWidth { fits = false }
                // The space before the part, widened to reach it
                if x > 0 || at >= spaceWidth { wider(at - x - spaceWidth) }
                appendWords(part.words, firstIndex: first, bigWordCount: metrics.bigWordCount, to: styled, attributes: attributes,
                            bigAttributes: bigAttributes, stretch: { wider(stretch) })
                x = at + partWidth
            }
            lineRanges.append(NSRange(location: lineStart, length: styled.length - lineStart))
        }
        if !fits { return nil }

        // Every scroll line must have stayed on one line
        let storage = NSTextStorage(attributedString: styled)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        for (li, line) in lines.enumerated() where line.kind != .plain && line.kind != .paragraph {
            let range = lineRanges[li]
            if range.length == 0 { continue }
            let firstGlyph = layoutManager.glyphIndexForCharacter(at: range.location)
            let lastGlyph = layoutManager.glyphIndexForCharacter(at: NSMaxRange(range) - 1)
            var fragment = NSRange()
            layoutManager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: &fragment)
            if !NSLocationInRange(lastGlyph, fragment) { return nil }
        }
        return TorahSongLayout(text: styled, width: width)
    }
}
