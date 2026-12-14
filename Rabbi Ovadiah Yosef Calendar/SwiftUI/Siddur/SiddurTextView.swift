//
//  SiddurTextView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The text of a siddur row, as the Android siddur's BigFirstWordsText: a paragraph opens with its first word or two in big letters,
//  with the first two lines of text beside them.
//
//  It is one text view, so selecting, copying and VoiceOver get the whole paragraph in order. The big words stay in the text but take
//  no room (their glyphs are null), and are drawn apart, at the top of the paragraph on the side the text starts from; the lines beside
//  them are narrowed by the text container, so they stay part of the paragraph and are justified like the rest of it.
//

import UIKit

extension NSAttributedString.Key {
    /// Big first words drawn apart: in the text, but laid out as nothing
    fileprivate static let siddurHidden = NSAttributedString.Key("siddurHidden")
}

/// How much bigger a paragraph's first words are than the rest of it (Android's BIG_WORDS_SCALE).
let bigWordsScale: CGFloat = 1.4

/// Space between the big words and the text beside them (Android's BIG_WORDS_GAP).
private let bigWordsGap: CGFloat = 8

/// A text container whose lines are narrowed where they start beside a paragraph's big words.
final class BigWordsTextContainer: NSTextContainer {
    struct Band {
        /// The top of the paragraph's first line
        var top: CGFloat
        /// How tall the big words are: lines starting above top + height are beside them
        var height: CGFloat
        /// The room the big words take, gap included
        var inset: CGFloat
        /// On the right (right-to-left text) or on the left
        var onRight: Bool
    }

    var bands: [Band] = []

    /// The size the siddur gives the text, kept when the text view resizes its container to its frame on every layout pass (which
    /// would lay the whole text out again for nothing)
    var fixedSize: CGSize?

    override var size: CGSize {
        get { super.size }
        set {
            let size = fixedSize ?? newValue
            if size != super.size {
                super.size = size
            }
        }
    }

    override var isSimpleRectangularTextContainer: Bool { bands.isEmpty }

    override func lineFragmentRect(forProposedRect proposedRect: CGRect, at characterIndex: Int, writingDirection baseWritingDirection: NSWritingDirection, remaining remainingRect: UnsafeMutablePointer<CGRect>?) -> CGRect {
        var rect = super.lineFragmentRect(forProposedRect: proposedRect, at: characterIndex, writingDirection: baseWritingDirection, remaining: remainingRect)
        for band in bands where rect.minY >= band.top - 0.5 && rect.minY < band.top + band.height {
            rect.size.width -= band.inset
            if !band.onRight {
                rect.origin.x += band.inset
            }
        }
        return rect
    }
}

/**
 * A row's text laid out for one width: the text as it is shown (unjustified and filled out by its spaces, its big words hidden or
 * made inline), where the big words go, and the height it all takes. It is made apart from any view, so the siddur can make the
 * layouts of the rows around the screen in the background and a row that comes on screen only shows its layout.
 */
struct SiddurTextLayout {
    struct BigWords {
        var range: NSRange
        var band: Int
        var text: NSAttributedString
        var size: CGSize
    }

    /// The view's whole width the layout is for, insets included
    let width: CGFloat
    let insets: UIEdgeInsets
    let text: NSAttributedString
    let bands: [BigWordsTextContainer.Band]
    let bigWords: [BigWords]
    /// The height the text needs, insets included
    let height: CGFloat

    /// Lays out [text] (its styles already resolved) at [width], with the first [bigWordCount] words of each paragraph big.
    /// Safe on any thread: it uses a text system of its own.
    static func make(text: NSAttributedString, bigWordCount: Int, isRtl: Bool, width: CGFloat, insets: UIEdgeInsets) -> SiddurTextLayout {
        Builder(text: text, bigWordCount: bigWordCount, isRtl: isRtl, width: width, insets: insets).build()
    }

    private final class Builder {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = BigWordsTextContainer(size: .zero)
        let hiding = HiddenGlyphs()
        let base: NSAttributedString
        let bigWordCount: Int
        let isRtl: Bool
        let width: CGFloat
        let insets: UIEdgeInsets
        let inner: CGFloat
        var bigWords: [BigWords] = []

        init(text: NSAttributedString, bigWordCount: Int, isRtl: Bool, width: CGFloat, insets: UIEdgeInsets) {
            base = text
            self.bigWordCount = bigWordCount
            self.isRtl = isRtl
            self.width = width
            self.insets = insets
            inner = max(0, width - insets.left - insets.right)
            storage.addLayoutManager(layoutManager)
            layoutManager.addTextContainer(container)
            layoutManager.delegate = hiding
            container.lineFragmentPadding = 0
            container.size = CGSize(width: inner, height: .greatestFiniteMagnitude)
        }

        func build() -> SiddurTextLayout {
            // the text goes into the text system once, already unjustified, so it is laid out from scratch only once
            let (unjustified, justify) = SiddurTextLayout.takeJustification(base)
            storage.setAttributedString(unjustified)
            if bigWordCount > 0 {
                layOutBigWords()
            }
            layoutManager.ensureLayout(for: container)
            var bottom = layoutManager.usedRect(for: container).maxY
            for big in bigWords {
                let band = container.bands[big.band]
                bottom = max(bottom, band.top + band.height)
            }
            // filling out the lines doesn't move a line break, so the height is the same, and the filled text is not laid out here again
            let text = NSMutableAttributedString(attributedString: storage)
            if justify {
                for (range, kern) in fills() {
                    text.addAttribute(.kern, value: kern, range: range)
                }
            }
            return SiddurTextLayout(width: width, insets: insets, text: text, bands: container.bands, bigWords: bigWords,
                                    height: ceil(bottom) + insets.top + insets.bottom)
        }

        /**
         * How much to widen each space so every line that doesn't end its paragraph is filled out (a little short of the line, so it
         * never wraps). Widening a line's spaces doesn't move its break, nor those of the lines after it.
         */
        private func fills() -> [(NSRange, CGFloat)] {
            let text = storage.string as NSString
            var fills: [(NSRange, CGFloat)] = []
            layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { rect, usedRect, _, glyphRange, _ in
                let characters = self.layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                let end = NSMaxRange(characters)
                // a paragraph's last line stays as it is
                if end >= text.length || [10, 0x2028, 0x2029].contains(text.character(at: end - 1)) { return }
                var last = end
                while last > characters.location && SiddurTextLayout.isSpace(text.character(at: last - 1)) { last -= 1 }
                var spaces: [Int] = []
                for i in characters.location..<last where text.character(at: i) == 32 && self.storage.attribute(.siddurHidden, at: i, effectiveRange: nil) == nil {
                    spaces.append(i)
                }
                let extra = rect.width - usedRect.width - 0.5
                guard !spaces.isEmpty, extra > 0 else { return }
                let each = extra / CGFloat(spaces.count)
                fills.append(contentsOf: spaces.map { (NSRange(location: $0, length: 1), each) })
            }
            return fills
        }

        /**
         * Lays out the big first words of every paragraph (paragraphs are split by a blank line).
         *
         * Each paragraph's first lines, as many as the big words are tall (two), are narrowed by the big words' width. Where that doesn't
         * work, the big words are just bigger in the text, on the first line: big words wider than half the line (very big text, where the
         * column beside them would be too narrow to read), or fewer than two lines beside them in a paragraph of more than one line.
         */
        private func layOutBigWords() {
            let text = storage.string as NSString
            var paragraphStart = 0
            while paragraphStart < text.length {
                let separator = text.range(of: "\n\n", range: NSRange(location: paragraphStart, length: text.length - paragraphStart))
                let paragraphEnd = separator.location == NSNotFound ? text.length : separator.location
                let start = paragraphStart
                paragraphStart = paragraphEnd + 2
                guard let big = SiddurTextLayout.bigWordsRange(text, start, paragraphEnd, bigWordCount) else { continue }

                let bigText = SiddurTextLayout.scaled(storage.attributedSubstring(from: big), by: bigWordsScale)
                let bigRect = bigText.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                let bigSize = CGSize(width: ceil(bigRect.width), height: ceil(bigRect.height))
                let inset = bigSize.width + bigWordsGap
                if inset > inner / 2 {
                    makeInline(big)
                    continue
                }

                // the space after the big words would show at the start of the first line, so it is hidden with them
                var hiddenEnd = NSMaxRange(big)
                while hiddenEnd < paragraphEnd, SiddurTextLayout.isSpace(text.character(at: hiddenEnd)), text.character(at: hiddenEnd) != 10 {
                    hiddenEnd += 1
                }
                let hidden = NSRange(location: big.location, length: hiddenEnd - big.location)
                storage.addAttribute(.siddurHidden, value: true, range: hidden)

                let top = lineTop(at: start)
                container.bands.append(.init(top: top, height: bigSize.height, inset: inset, onRight: isRtl))
                invalidate(from: start)

                let paragraph = NSRange(location: start, length: paragraphEnd - start)
                let lines = lineRects(in: paragraph)
                let beside = lines.filter { $0.minY < top + bigSize.height }.count
                if beside < 2 && lines.count > 1 {
                    container.bands.removeLast()
                    storage.removeAttribute(.siddurHidden, range: hidden)
                    makeInline(big)
                    continue
                }
                if lines.count == 1, let line = lines.first {
                    // A paragraph of one line (such as Hodu): what comes after it starts below the big words
                    let style = (storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle ?? .default).mutableCopy() as! NSMutableParagraphStyle
                    style.paragraphSpacing = max(0, top + bigSize.height - line.maxY)
                    storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: min(text.length, paragraphEnd + 1) - start))
                    invalidate(from: start)
                }
                let shown = NSMutableAttributedString(attributedString: bigText)
                shown.removeAttribute(.siddurHidden, range: NSRange(location: 0, length: shown.length))
                bigWords.append(.init(range: big, band: container.bands.count - 1, text: shown, size: bigSize))
            }
        }

        /// The big words bigger in the text itself, on the paragraph's first line.
        private func makeInline(_ range: NSRange) {
            storage.replaceCharacters(in: range, with: SiddurTextLayout.scaled(storage.attributedSubstring(from: range), by: bigWordsScale))
            invalidate(from: range.location)
        }

        private func invalidate(from location: Int) {
            let range = NSRange(location: location, length: storage.length - location)
            layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }

        private func lineTop(at characterIndex: Int) -> CGFloat {
            let glyph = layoutManager.glyphIndexForCharacter(at: characterIndex)
            return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        }

        private func lineRects(in characters: NSRange) -> [CGRect] {
            let glyphs = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            var rects: [CGRect] = []
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                rects.append(rect)
            }
            return rects
        }
    }

    /**
     * [text] with its justification taken off, and whether it had any: TextKit justifies a line with few words by spacing out its
     * letters too, where the Android siddur only widens the spaces between the words. The text is laid out unjustified and its lines
     * filled out by their spaces.
     */
    private static func takeJustification(_ text: NSAttributedString) -> (NSAttributedString, Bool) {
        let result = NSMutableAttributedString(attributedString: text)
        var justified = false
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.alignment == .justified else { return }
            justified = true
            let natural = style.mutableCopy() as! NSMutableParagraphStyle
            natural.alignment = .natural
            result.addAttribute(.paragraphStyle, value: natural, range: range)
        }
        return (result, justified)
    }

    private static func scaled(_ text: NSAttributedString, by scale: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            if let font = value as? UIFont {
                result.addAttribute(.font, value: font.withSize(font.pointSize * scale), range: range)
            }
        }
        return result
    }

    static func isSpace(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// Where the first [count] words of text[from, to) are, or nil if there is no text after them. The big words stop at a line break.
    static func bigWordsRange(_ text: NSString, _ from: Int, _ to: Int, _ count: Int) -> NSRange? {
        var i = from
        while i < to && isSpace(text.character(at: i)) { i += 1 }
        let start = i
        var words = 0
        while i < to {
            while i < to && !isSpace(text.character(at: i)) { i += 1 }
            words += 1
            if words == count { break }
            var next = i
            while next < to && isSpace(text.character(at: next)) && text.character(at: next) != 10 { next += 1 }
            if next >= to || text.character(at: next) == 10 { break }
            i = next
        }
        if i == start || text.substring(with: NSRange(location: i, length: to - i)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return NSRange(location: start, length: i - start)
    }
}

/// Makes the hidden big words take no room: their glyphs are null.
final class HiddenGlyphs: NSObject, NSLayoutManagerDelegate {
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>, font aFont: UIFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let textStorage = layoutManager.textStorage else { return 0 }
        var hiddenRange = NSRange(location: NSNotFound, length: 0)
        var anyHidden = false
        for i in 0..<glyphRange.length {
            let index = charIndexes[i]
            if !NSLocationInRange(index, hiddenRange) {
                if textStorage.attribute(.siddurHidden, at: index, longestEffectiveRange: &hiddenRange, in: NSRange(location: 0, length: textStorage.length)) == nil {
                    hiddenRange = NSRange(location: NSNotFound, length: 0)
                    continue
                }
            }
            anyHidden = true
            break
        }
        guard anyHidden else { return 0 }
        let properties = UnsafeMutablePointer<NSLayoutManager.GlyphProperty>.allocate(capacity: glyphRange.length)
        defer { properties.deallocate() }
        for i in 0..<glyphRange.length {
            properties[i] = textStorage.attribute(.siddurHidden, at: charIndexes[i], effectiveRange: nil) != nil ? .null : props[i]
        }
        layoutManager.setGlyphs(glyphs, properties: properties, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }
}

final class SiddurTextView: UITextView, UITextViewDelegate {

    private let storage = NSTextStorage()
    private let bigWordsLayoutManager = NSLayoutManager()
    private let container = BigWordsTextContainer(size: .zero)
    private let hiding = HiddenGlyphs()
    private var base = NSAttributedString()
    private var bigWordCount = 0
    private var isRtl = true
    /// The layout shown, and one made ahead of time that it may take
    private var layout: SiddurTextLayout?
    private var offered: SiddurTextLayout?
    private var bigWordLabels: [UILabel] = []
    private var labelPool: [UILabel] = []

    /// Called with each layout the view makes itself, so it can be kept for when the row comes back
    var onLayout: ((SiddurTextLayout) -> Void)?

    init() {
        storage.addLayoutManager(bigWordsLayoutManager)
        bigWordsLayoutManager.addTextContainer(container)
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        super.init(frame: .zero, textContainer: container)
        bigWordsLayoutManager.delegate = hiding
        delegate = self
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        clipsToBounds = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows [text] (its styles already resolved to fonts and colors), with the first [bigWordCount] words of each paragraph big.
    /// [layout], made ahead of time for this text, is taken when the view's width and insets are those it was made for.
    func set(text: NSAttributedString, bigWordCount: Int, isRtl: Bool, layout: SiddurTextLayout? = nil) {
        base = text
        self.bigWordCount = bigWordCount
        self.isRtl = isRtl
        self.layout = nil
        offered = layout
        setNeedsLayout()
    }

    /// The height the text needs at [width] (the view's whole width, insets included).
    func height(forWidth width: CGFloat) -> CGFloat {
        prepare(width: width)
        return layout?.height ?? 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        prepare(width: bounds.width)
    }

    private func prepare(width: CGFloat) {
        guard width > 0 else { return }
        if let layout, layout.width == width, layout.insets == textContainerInset { return }
        let next: SiddurTextLayout
        if let offered, offered.width == width, offered.insets == textContainerInset {
            next = offered
        } else {
            next = SiddurTextLayout.make(text: base, bigWordCount: bigWordCount, isRtl: isRtl, width: width, insets: textContainerInset)
            onLayout?(next)
        }
        show(next)
    }

    /// Puts [layout] in the text system: one change, laid out when it is drawn.
    private func show(_ layout: SiddurTextLayout) {
        self.layout = layout
        container.bands = layout.bands
        let size = CGSize(width: max(0, layout.width - layout.insets.left - layout.insets.right), height: .greatestFiniteMagnitude)
        if container.size != size {
            // a new width lays the text out again at once: the old text is taken out first, so only the new one is laid out
            storage.setAttributedString(NSAttributedString())
            container.fixedSize = size
            container.size = size
        }
        storage.setAttributedString(layout.text)
        bigWordLabels.forEach { $0.removeFromSuperview(); labelPool.append($0) }
        bigWordLabels = layout.bigWords.map { big in
            let label = labelPool.popLast() ?? UILabel()
            label.attributedText = big.text
            label.isAccessibilityElement = false
            label.numberOfLines = 1
            let band = layout.bands[big.band]
            let x = band.onRight ? layout.insets.left + container.size.width - big.size.width : layout.insets.left
            label.frame = CGRect(x: x, y: layout.insets.top + band.top, width: big.size.width, height: big.size.height)
            addSubview(label)
            return label
        }
        updateBigWordsSelection()
    }

    // MARK: Selection also paints the big words

    func textViewDidChangeSelection(_ textView: UITextView) {
        updateBigWordsSelection()
    }

    private func updateBigWordsSelection() {
        guard let layout else { return }
        let selected = selectedRange
        for (big, label) in zip(layout.bigWords, bigWordLabels) {
            let isSelected = selected.length > 0 && NSIntersectionRange(selected, big.range).length > 0
            label.backgroundColor = isSelected ? tintColor.withAlphaComponent(0.25) : .clear
        }
    }
}
