import CoreGraphics
import CoreText
import Foundation

enum BriefFailure: LocalizedError {
    case tooLarge, invalidText, unavailable

    var errorDescription: String? {
        switch self {
        case .tooLarge: "This selection is too large to print. Choose fewer records or use the data export."
        case .invalidText: "A character cannot fit on the page. Check the selected text before printing."
        case .unavailable: "Mendgrove couldn’t prepare the PDF. Try a smaller selection."
        }
    }
}

/// Text layout uses actual Core Text glyph metrics, including fallback fonts for non-Latin text.
/// A line of cells shares one baseline. Its tallest ascender and lowest descender define the row.
struct BriefFont {
    let attributes: [NSAttributedString.Key: Any]
    let size: CGFloat

    init(_ size: CGFloat, _ color: CGColor, _ face: String = "HelveticaNeue", tracking: CGFloat = 0) {
        let font = CTFontCreateWithName(face as CFString, size, nil)
        self.size = size
        self.attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): tracking,
            NSAttributedString.Key(kCTLigatureAttributeName as String): 0
        ]
    }

    func single(_ string: String) -> BriefLine {
        let attributed = NSAttributedString(string: string, attributes: attributes)
        return BriefLine(CTLineCreateWithAttributedString(attributed), size: size)
    }

    func lines(_ value: String, width: CGFloat) throws -> [BriefLine] {
        guard value.utf8.count <= 1_048_576 else { throw BriefFailure.tooLarge }
        let clean = value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
            .replacingOccurrences(of: "\u{0}", with: "�")
        var result: [BriefLine] = []
        for paragraph in clean.components(separatedBy: .newlines) {
            try Task.checkCancellation()
            if paragraph.isEmpty {
                if result.last?.width != 0 { result.append(single("")) }
                continue
            }
            let attributed = NSAttributedString(string: paragraph, attributes: attributes)
            let setter = CTTypesetterCreateWithAttributedString(attributed)
            var offset = 0
            while offset < attributed.length {
                guard result.count < 30_000 else { throw BriefFailure.tooLarge }
                if result.count.isMultiple(of: 128) { try Task.checkCancellation() }
                var count = CTTypesetterSuggestLineBreak(setter, offset, width - 1)
                if count == 0 { count = CTTypesetterSuggestClusterBreak(setter, offset, width - 1) }
                guard count > 0 else { throw BriefFailure.invalidText }
                var line = BriefLine(CTTypesetterCreateLine(setter, CFRange(location: offset, length: count)), size: size)
                if line.width > width {
                    count = CTTypesetterSuggestClusterBreak(setter, offset, width - 1)
                    guard count > 0 else { throw BriefFailure.invalidText }
                    line = BriefLine(CTTypesetterCreateLine(setter, CFRange(location: offset, length: count)), size: size)
                }
                guard line.width <= width + 0.1 else { throw BriefFailure.invalidText }
                result.append(line)
                offset += count
            }
        }
        return result
    }

    /// Only for running headers. The original full text always appears in the main flow.
    func running(_ value: String, width: CGFloat) -> BriefLine {
        let clean = value.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let line = single(clean)
        if line.width <= width { return line }
        let mark = single("…")
        guard let result = CTLineCreateTruncatedLine(line.line, width - 1, .end, mark.line) else { return mark }
        return BriefLine(result, size: size)
    }
}

struct BriefLine {
    let line: CTLine
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let height: CGFloat

    init(_ line: CTLine, size: CGFloat) {
        var up: CGFloat = 0, down: CGFloat = 0, space: CGFloat = 0
        let length = CTLineGetTypographicBounds(line, &up, &down, &space)
        self.line = line
        self.width = max(0, length - CTLineGetTrailingWhitespaceWidth(line))
        self.ascent = up
        self.descent = down
        self.height = ceil(max(size * 1.3, up + down + max(space, 1.3)))
    }

    var baseline: CGFloat { (height + ascent - descent) / 2 }

    func draw(in context: CGContext, left: CGFloat, baseline: CGFloat) {
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: left, y: 792 - baseline)
        CTLineDraw(line, context)
    }
}

struct BriefCell {
    let offset: CGFloat
    let width: CGFloat
    let alignRight: Bool
    let lines: [BriefLine]

    init(_ offset: CGFloat, _ width: CGFloat, _ paragraphs: [(String?, BriefFont)],
         alignRight: Bool = false) throws {
        self.offset = offset
        self.width = width
        self.alignRight = alignRight
        var result: [BriefLine] = []
        for (text, font) in paragraphs {
            guard let text, !text.isEmpty else { continue }
            result += try font.lines(text, width: width)
        }
        self.lines = result
    }
}

struct BriefBand {
    let spans: [(offset: CGFloat, line: BriefLine)]
    let height: CGFloat
    let baseline: CGFloat

    static func rows(_ cells: [BriefCell]) -> [BriefBand] {
        let count = cells.map { $0.lines.count }.max() ?? 0
        return (0..<count).map { index in
            var spans: [(CGFloat, BriefLine)] = []
            var ascent: CGFloat = 0, descent: CGFloat = 0, height: CGFloat = 0
            for cell in cells where index < cell.lines.count {
                let line = cell.lines[index]
                let x = cell.offset + (cell.alignRight ? cell.width - line.width : 0)
                spans.append((x, line))
                ascent = max(ascent, line.ascent)
                descent = max(descent, line.descent)
                height = max(height, line.height)
            }
            height = max(height, ceil(ascent + descent + 1.3))
            return BriefBand(spans: spans, height: height, baseline: (height + ascent - descent) / 2)
        }
    }

    static func space(_ height: CGFloat) -> BriefBand {
        BriefBand(spans: [], height: height, baseline: 0)
    }
}
