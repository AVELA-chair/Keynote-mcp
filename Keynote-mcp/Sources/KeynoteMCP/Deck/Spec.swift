import Foundation

// MARK: - Geometry

struct Rect {
    var x = 0.0, y = 0.0, w = 0.0, h = 0.0
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    func inset(_ p: Insets) -> Rect { Rect(x: x + p.l, y: y + p.t, w: max(0, w - p.l - p.r), h: max(0, h - p.t - p.b)) }
    func intersects(_ o: Rect) -> Bool { x < o.maxX - 0.5 && o.x < maxX - 0.5 && y < o.maxY - 0.5 && o.y < maxY - 0.5 }
}
struct Insets { var t = 0.0, r = 0.0, b = 0.0, l = 0.0 }

// MARK: - Colour

struct RGBA: Equatable {
    var r: Double, g: Double, b: Double, a: Double = 1   // 0...1
    var hex: String { String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
    var alpha100k: Int { Int((a * 100_000).rounded()) }

    /// "#RGB", "#RRGGBB", "#RRGGBBAA", "clear"
    static func parse(_ s: String) -> RGBA? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if t == "clear" || t == "transparent" || t == "none" { return RGBA(r: 0, g: 0, b: 0, a: 0) }
        var h = t.hasPrefix("#") ? String(t.dropFirst()) : t
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        if h.count == 6 { return RGBA(r: Double((v >> 16) & 255) / 255, g: Double((v >> 8) & 255) / 255, b: Double(v & 255) / 255) }
        return RGBA(r: Double((v >> 24) & 255) / 255, g: Double((v >> 16) & 255) / 255, b: Double((v >> 8) & 255) / 255, a: Double(v & 255) / 255)
    }
    /// WCAG relative luminance
    var luminance: Double {
        func f(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
    }
    func over(_ bg: RGBA) -> RGBA {
        RGBA(r: r * a + bg.r * (1 - a), g: g * a + bg.g * (1 - a), b: b * a + bg.b * (1 - a))
    }
    static func contrast(_ a: RGBA, _ b: RGBA) -> Double {
        let l1 = max(a.luminance, b.luminance), l2 = min(a.luminance, b.luminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }
}

enum Fill {
    case solid(RGBA)
    case gradient(from: RGBA, to: RGBA, angle: Double)
    var representative: RGBA {
        switch self {
        case .solid(let c): return c
        case .gradient(let a, let b, _): return RGBA(r: (a.r + b.r) / 2, g: (a.g + b.g) / 2, b: (a.b + b.b) / 2)
        }
    }
}

// MARK: - Dimension

enum Dim {
    case pt(Double), pct(Double), auto, fill
}

// MARK: - Theme

struct Theme {
    var colors: [String: RGBA]
    var headingFont: String
    var bodyFont: String
    var sizes: [String: Double]   // named type scale at 1080 reference
    var radius: [String: Double]  // named corner radii

    static let defaults = Theme(colors: [:], headingFont: "Helvetica Neue", bodyFont: "Helvetica Neue",
        sizes: ["display": 132, "title": 84, "heading": 56, "subtitle": 44, "body": 36, "label": 28, "caption": 24, "micro": 20],
        radius: ["none": 0, "sm": 10, "md": 20, "lg": 32, "pill": 9999])

    /// Built-in palettes. A spec can pick one with theme.preset and override any token.
    static func preset(_ name: String) -> [String: String]? {
        switch name.lowercased() {
        case "midnight": return ["bg": "#0B0D1A", "surface": "#15182B", "line": "#2A2E48", "text": "#FFFFFF", "muted": "#B4B8D4", "accent": "#9D7CFF", "accent2": "#3FE0C8", "accent3": "#FF7AB6"]
        case "paper":    return ["bg": "#FAF8F4", "surface": "#FFFFFF", "line": "#E4DFD6", "text": "#1B1B1F", "muted": "#5E5B57", "accent": "#C2410C", "accent2": "#0F766E", "accent3": "#4338CA"]
        case "ink":      return ["bg": "#000000", "surface": "#111111", "line": "#2B2B2B", "text": "#F5F5F7", "muted": "#A1A1A6", "accent": "#2997FF", "accent2": "#30D158", "accent3": "#FF9F0A"]
        case "daylight": return ["bg": "#FFFFFF", "surface": "#F5F5F7", "line": "#D2D2D7", "text": "#1D1D1F", "muted": "#6E6E73", "accent": "#0071E3", "accent2": "#34C759", "accent3": "#FF9500"]
        default: return nil
        }
    }
}

// MARK: - Spec errors

struct SpecError: Error, LocalizedError {
    let path: String, message: String
    var errorDescription: String? { "Invalid deck spec at \(path): \(message)" }
}

// MARK: - Text spec

struct Run { var text: String; var color: RGBA?; var bold: Bool?; var italic: Bool?; var size: Double? }

struct TextSpec {
    var paragraphs: [[Run]] = []
    var font: String
    var size: Double
    var bold = false
    var italic = false
    var color: RGBA
    var align = "left"          // left | center | right
    var valign = "top"          // top | middle | bottom
    var lineHeight = 1.15
    var tracking = 0.0          // extra letter spacing in points
    var upper = false
    var autofitMin: Double?     // shrink to fit down to this size
    var maxLines: Int?
    var plain: String { paragraphs.map { $0.map(\.text).joined() }.joined(separator: "\n") }
}

// MARK: - Node

final class Node {
    var type: String
    var path: String
    var id: String?
    // sizing
    var x: Dim?, y: Dim?, w: Dim?, h: Dim?
    var flex: Double?
    var aspect: Double?                 // width / height for images, shapes
    var minW: Double?, minH: Double?
    var alignSelf: String?              // start | center | end | stretch (cross axis)
    // container layout
    var dir = "v"                       // v | h
    var gap = 0.0
    var padding = Insets()
    var align = "stretch"               // cross axis alignment of children
    var justify = "start"               // main axis: start | center | end | between
    var cols: Int?
    var minCell: Double?
    var rowHeight: Dim?
    var children: [Node] = []
    // visual
    var shape = "rect"                  // rect | roundRect | ellipse | pill
    var fill: Fill?
    var stroke: RGBA?
    var strokeWidth = 1.0
    var radius = 0.0
    var opacity = 1.0
    var shadow = false
    // text
    var text: TextSpec?
    var textInset = Insets()
    // image
    var imagePath: String?
    var videoPath: String?              // a "video" node: a placeholder frame, filled with a real movie after import
    var loop = true
    var volume = 0
    var anim: AnimSpec?                 // entrance animation (written as PowerPoint timing; Keynote imports it)
    var bleed = false                   // true: full-bleed or edge text on purpose, skip the safe-margin warning
    var bgUnknown = false               // true when a picture sits behind this text, so contrast can't be judged
    var fit = "cover"                   // cover | contain
    var focus = (x: 0.5, y: 0.5)
    var alt: String?
    // table
    var rows: [[String]] = []
    var colWidths: [Double] = []
    var header = true
    var zebra = false
    var rowH: Double?
    var cellPad = 14.0
    var headerColor: RGBA?
    var lineColor: RGBA?
    var colAlign: [String] = []
    var boldFirstCol = false
    var colColors: [RGBA?] = []

    // computed by layout
    var frame = Rect()
    var bgBehind: RGBA = RGBA(r: 1, g: 1, b: 1)    // resolved backdrop for contrast lint

    init(type: String, path: String) { self.type = type; self.path = path }
    var isContainer: Bool { ["stack", "grid", "layer"].contains(type) }
}

struct SlideSpec {
    var index: Int
    var background: Fill
    var notes: String?
    var root: Node
    var name: String?
}

struct DeckSpec {
    var title: String
    var canvasW: Double, canvasH: Double
    var theme: Theme
    var slides: [SlideSpec]
    var scale: Double { min(canvasW, canvasH) / 1080 }
    var margin: Double { 96 * scale }
}
