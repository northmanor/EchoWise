import Foundation

/// Inline HTML that models put into Markdown for color and size, e.g.
/// `<span style="color:#d32f2f;font-size:18px">风险</span>`, `<font color="red" size="5">`, `<mark>`, `<u>`,
/// `<big>` / `<small>`, `<br>`, plus `==高亮==`. Markdown itself has no color syntax, so this is what shows up.
///
/// `mark(_:)` replaces every tag with a private-use marker character, so the result can still be fed to the
/// Markdown parser as a whole (`**加粗 <span …>红字</span>**` keeps working), and the renderer applies
/// `styles[i]` between open marker *i* and the matching close marker afterwards.
public struct RGBA: Equatable, Sendable {
    public var r, g, b, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    /// WCAG relative luminance (0 = black, 1 = white).
    public var luminance: Double {
        func c(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * c(r) + 0.7152 * c(g) + 0.0722 * c(b)
    }
}

public struct InlineStyle: Equatable, Sendable {
    public var color: RGBA?
    public var background: RGBA?
    /// Absolute size in points, or a multiplier of the surrounding text size.
    public var points: Double?
    public var scale: Double?
    public var bold = false, italic = false, underline = false, strike = false
    public init() {}
    public var isEmpty: Bool { self == InlineStyle() }

    /// Inner style wins; flags accumulate.
    public func merged(over outer: InlineStyle) -> InlineStyle {
        var s = outer
        if let c = color { s.color = c }
        if let b = background { s.background = b }
        if let p = points { s.points = p; s.scale = nil }
        if let k = scale {
            if let p = outer.points { s.points = p * k; s.scale = nil } else { s.scale = (outer.scale ?? 1) * k }
        }
        s.bold = s.bold || bold; s.italic = s.italic || italic
        s.underline = s.underline || underline; s.strike = s.strike || strike
        return s
    }

    /// Final font size for text whose block size is `base`, kept readable.
    public func size(base: Double) -> Double? {
        guard points != nil || scale != nil else { return nil }
        return min(48, max(9, points ?? base * (scale ?? 1)))
    }
}

public enum InlineHTML {
    /// U+E000 + i opens style i; U+F8FF closes the most recent open style.
    public static let openBase: UInt32 = 0xE000
    public static let close: Character = "\u{F8FF}"
    public static let maxStyles = 0x1000

    public static func isOpen(_ c: Character) -> Int? {
        guard let v = c.unicodeScalars.first?.value, c.unicodeScalars.count == 1,
              v >= openBase, v < openBase + UInt32(maxStyles) else { return nil }
        return Int(v - openBase)
    }

    /// Cheap check so plain transcripts skip the work.
    public static func mayContainMarkup(_ s: String) -> Bool { s.contains("<") || s.contains("==") }

    private static let tagRE = try! NSRegularExpression(pattern: #"<!--[\s\S]*?-->|<(/?)([A-Za-z][A-Za-z0-9]*)((?:\s+[^<>]*?)?)\s*(/?)>"#)
    private static let highlightRE = try! NSRegularExpression(pattern: #"==(?=\S)(.+?)(?<=\S)=="#)

    public static func mark(_ input: String) -> (text: String, styles: [InlineStyle]) {
        var styles: [InlineStyle] = []
        var out = ""
        // Leave `code spans` literal: tags inside them are shown, not interpreted.
        for (i, part) in input.components(separatedBy: "`").enumerated() {
            if i > 0 { out += "`" }
            out += i % 2 == 1 ? part : markSegment(part, &styles)
        }
        return (out, styles)
    }

    private static func markSegment(_ s: String, _ styles: inout [InlineStyle]) -> String {
        guard mayContainMarkup(s) else { return s }
        var text = s
        // ==高亮== -> <mark>
        if text.contains("==") {
            let ns = text as NSString
            text = highlightRE.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "<mark>$1</mark>")
        }
        guard text.contains("<") else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in tagRE.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = m.range.location + m.range.length
            guard m.range(at: 2).location != NSNotFound else { continue }   // comment: drop
            let closing = ns.substring(with: m.range(at: 1)) == "/"
            let name = ns.substring(with: m.range(at: 2)).lowercased()
            let attrs = m.range(at: 3).location == NSNotFound ? "" : ns.substring(with: m.range(at: 3))
            let selfClosing = m.range(at: 4).location != NSNotFound && ns.substring(with: m.range(at: 4)) == "/"
            switch name {
            case "br": out += "\n"; continue
            case "hr", "img", "wbr", "meta", "link", "input": continue
            default: break
            }
            if closing { out.append(close); continue }
            if selfClosing { continue }
            guard styles.count < maxStyles, let scalar = Unicode.Scalar(openBase + UInt32(styles.count)) else { continue }
            styles.append(style(tag: name, attributes: attrs))
            out.append(Character(scalar))
        }
        out += ns.substring(from: last)
        return out
    }

    // MARK: tag + CSS -> style
    static func style(tag: String, attributes: String) -> InlineStyle {
        var s = InlineStyle()
        switch tag {
        case "b", "strong": s.bold = true
        case "i", "em", "cite", "var": s.italic = true
        case "u", "ins": s.underline = true
        case "s", "del", "strike": s.strike = true
        case "mark": s.background = RGBA(1, 0.92, 0.23)
        case "big": s.scale = 1.2
        case "small", "sub", "sup": s.scale = 0.85
        case "h1": s.scale = 1.7; s.bold = true
        case "h2": s.scale = 1.4; s.bold = true
        case "h3": s.scale = 1.2; s.bold = true
        default: break
        }
        let a = parseAttributes(attributes)
        if let c = a["color"].flatMap(parseColor) { s.color = c }
        if let c = a["bgcolor"].flatMap(parseColor) { s.background = c }
        if tag == "font", let sz = a["size"] { s.scale = fontTagScale(sz) }
        if let css = a["style"] { apply(css: css, to: &s) }
        return s
    }

    static func parseAttributes(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        let re = try! NSRegularExpression(pattern: #"([A-Za-z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#)
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let k = ns.substring(with: m.range(at: 1)).lowercased()
            let v = (2...4).compactMap { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }.first ?? ""
            out[k] = v
        }
        return out
    }

    static func apply(css: String, to s: inout InlineStyle) {
        for decl in css.split(separator: ";") {
            let kv = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            let v = kv[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces)
            switch kv[0].lowercased() {
            case "color": if let c = parseColor(v) { s.color = c }
            case "background", "background-color": if let c = parseColor(v) { s.background = c }
            case "font-size": parseSize(v, into: &s)
            case "font-weight": s.bold = v == "bold" || v == "bolder" || (Int(v) ?? 400) >= 600
            case "font-style": s.italic = v == "italic" || v == "oblique"
            case "text-decoration", "text-decoration-line":
                if v.contains("underline") { s.underline = true }
                if v.contains("line-through") { s.strike = true }
            default: break
            }
        }
    }

    static func parseSize(_ v: String, into s: inout InlineStyle) {
        let t = v.lowercased()
        let keywords: [String: Double] = ["xx-small": 0.6, "x-small": 0.75, "small": 0.85, "smaller": 0.85, "medium": 1,
                                          "large": 1.2, "larger": 1.2, "x-large": 1.5, "xx-large": 1.9, "xxx-large": 2.4]
        if let k = keywords[t] { s.scale = k; s.points = nil; return }
        let num = Double(t.prefix { "0123456789.".contains($0) })
        guard let n = num, n > 0 else { return }
        if t.hasSuffix("px") || t.hasSuffix("pt") { s.points = n; s.scale = nil }
        else if t.hasSuffix("rem") || t.hasSuffix("em") { s.scale = n; s.points = nil }
        else if t.hasSuffix("%") { s.scale = n / 100; s.points = nil }
        else { s.points = n; s.scale = nil }
    }

    /// `<font size>`: 1-7 (3 = normal) or relative "+1" / "-2".
    static func fontTagScale(_ v: String) -> Double? {
        let table: [Double] = [0.63, 0.82, 1, 1.13, 1.5, 2, 3]
        let t = v.trimmingCharacters(in: .whitespaces)
        guard let n = Int(t.replacingOccurrences(of: "+", with: "")) else { return nil }
        let idx = (t.hasPrefix("+") || t.hasPrefix("-")) ? 3 + n : n
        return table[min(7, max(1, idx)) - 1]
    }

    static let named: [String: RGBA] = {
        func h(_ x: UInt32) -> RGBA { RGBA(Double(x >> 16 & 0xFF) / 255, Double(x >> 8 & 0xFF) / 255, Double(x & 0xFF) / 255) }
        return ["black": h(0x000000), "white": h(0xFFFFFF), "red": h(0xE53935), "green": h(0x2E7D32), "blue": h(0x1E64D2),
                "orange": h(0xF57C00), "yellow": h(0xFFEB3B), "purple": h(0x8E24AA), "pink": h(0xD81B60), "brown": h(0x795548),
                "gray": h(0x808080), "grey": h(0x808080), "silver": h(0xC0C0C0), "gold": h(0xFFC107), "teal": h(0x00897B),
                "navy": h(0x000080), "maroon": h(0x800000), "olive": h(0x808000), "lime": h(0x7CB342), "aqua": h(0x00BCD4),
                "cyan": h(0x00BCD4), "magenta": h(0xD81B60), "fuchsia": h(0xD81B60), "indigo": h(0x3949AB), "violet": h(0x8E24AA),
                "crimson": h(0xDC143C), "tomato": h(0xFF6347), "coral": h(0xFF7F50), "darkred": h(0x8B0000),
                "darkgreen": h(0x006400), "darkblue": h(0x00008B), "darkorange": h(0xFF8C00), "lightgray": h(0xD3D3D3),
                "lightgrey": h(0xD3D3D3), "darkgray": h(0xA9A9A9), "darkgrey": h(0xA9A9A9), "lightyellow": h(0xFFF9C4),
                "lightblue": h(0xBBDEFB), "lightgreen": h(0xC8E6C9), "lightpink": h(0xF8BBD0)]
    }()

    public static func parseColor(_ raw: String) -> RGBA? {
        let v = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if let n = named[v] { return n }
        if v.hasPrefix("#") {
            var hex = String(v.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let x = UInt64(hex, radix: 16) else { return nil }
            let has = hex.count == 8
            let r = Double((x >> (has ? 24 : 16)) & 0xFF) / 255, g = Double((x >> (has ? 16 : 8)) & 0xFF) / 255
            let b = Double((x >> (has ? 8 : 0)) & 0xFF) / 255, a = has ? Double(x & 0xFF) / 255 : 1
            return RGBA(r, g, b, a)
        }
        if v.hasPrefix("rgb") {
            let nums = v.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).compactMap { Double($0.replacingOccurrences(of: "%", with: "")) }
            guard nums.count >= 3 else { return nil }
            return RGBA(min(nums[0], 255) / 255, min(nums[1], 255) / 255, min(nums[2], 255) / 255, nums.count > 3 ? min(nums[3], 1) : 1)
        }
        return nil
    }
}
