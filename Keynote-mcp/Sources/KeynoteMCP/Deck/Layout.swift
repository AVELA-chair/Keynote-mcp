import Foundation
import AVFoundation
import AppKit
import ImageIO

// MARK: - Text measurement (AppKit, in-process, microseconds)

enum TextMetrics {
    static func nsFont(_ name: String, _ size: Double, bold: Bool, italic: Bool) -> NSFont {
        var f: NSFont = NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size)
        let fm = NSFontManager.shared
        if bold { f = fm.convert(f, toHaveTrait: .boldFontMask) }
        if italic { f = fm.convert(f, toHaveTrait: .italicFontMask) }
        return f
    }

    static func fontInstalled(_ name: String) -> Bool { NSFont(name: name, size: 12) != nil }

    static func attributed(_ t: TextSpec, size: Double) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let ps = NSMutableParagraphStyle()
        ps.lineHeightMultiple = t.lineHeight
        ps.alignment = t.align == "center" ? .center : (t.align == "right" ? .right : .left)
        for (i, para) in t.paragraphs.enumerated() {
            for r in para {
                let sz = (r.size ?? t.size) * (size / t.size)
                let font = nsFont(t.font, sz, bold: r.bold ?? t.bold, italic: r.italic ?? t.italic)
                out.append(NSAttributedString(string: r.text, attributes: [.font: font, .paragraphStyle: ps, .kern: t.tracking]))
            }
            if i < t.paragraphs.count - 1 { out.append(NSAttributedString(string: "\n", attributes: [.font: nsFont(t.font, size, bold: t.bold, italic: t.italic), .paragraphStyle: ps])) }
        }
        return out
    }

    /// Height/width the text needs when wrapped at `width` (nil = no wrapping).
    static func measure(_ t: TextSpec, size: Double, width: Double?) -> (w: Double, h: Double, lines: Int) {
        let s = attributed(t, size: size)
        if s.length == 0 { return (0, size * t.lineHeight * 1.2, 1) }
        let box = NSSize(width: width.map { max(1, $0) } ?? 100_000, height: 100_000)
        let r = s.boundingRect(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading])
        let lh = nsFont(t.font, size, bold: t.bold, italic: t.italic).boundingRectForFont.height * t.lineHeight
        return (ceil(r.width), ceil(r.height), max(1, Int((r.height / max(1, lh)).rounded())))
    }
}

// MARK: - Image sizes (header only, no decoding)

enum ImageInfo {
    nonisolated(unsafe) private static var cache: [String: (Double, Double)] = [:]
    private static let lock = NSLock()
    static func size(_ path: String) -> (w: Double, h: Double)? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[path] { return (c.0, c.1) }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Double, var h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
        cache[path] = (w, h)
        return (w, h)
    }
}

// MARK: - Video sizes

enum VideoInfo {
    static func aspect(_ path: String) -> Double? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let t = asset.tracks(withMediaType: .video).first else { return nil }
        let sz = t.naturalSize.applying(t.preferredTransform)
        let w = abs(sz.width), h = abs(sz.height)
        return h > 0 ? Double(w / h) : nil
    }
}

// MARK: - Layout engine

struct LayoutEngine {
    let deck: DeckSpec
    var s: Double { deck.scale }

    func run() {
        for slide in deck.slides {
            let canvas = Rect(x: 0, y: 0, w: deck.canvasW, h: deck.canvasH)
            place(slide.root, in: canvas)
            fitText(slide.root)
            resolveBackdrop(slide.root, backdrop: slide.background.representative)
        }
    }

    // MARK: dimension helpers
    func fixed(_ d: Dim?, _ parent: Double) -> Double? {
        switch d {
        case .pt(let v)?: return v
        case .pct(let p)?: return parent * p
        default: return nil
        }
    }

    // MARK: natural sizes
    func natural(_ n: Node, availW: Double) -> (w: Double, h: Double) {
        let padW = n.padding.l + n.padding.r, padH = n.padding.t + n.padding.b
        switch (n.type == "shape" && n.text != nil) ? "text" : n.type {
        case "text":
            guard let t = n.text else { return (0, 0) }
            let fw = fixed(n.w, availW)
            let inW = (fw ?? availW) - n.textInset.l - n.textInset.r
            let single = TextMetrics.measure(t, size: t.size, width: nil)
            let m = TextMetrics.measure(t, size: t.size, width: max(1, inW))
            // shrink-to-fit width gets a small safety pad so Keynote never wraps a label
            let w = fw ?? min(availW, min(m.w, single.w) * 1.04 + 4 + n.textInset.l + n.textInset.r)
            return (w, fixed(n.h, 0) ?? (m.h + n.textInset.t + n.textInset.b))
        case "image":
            let fw = fixed(n.w, availW), fh = fixed(n.h, 0)
            let ratio = n.aspect ?? n.imagePath.flatMap { ImageInfo.size($0) }.map { $0.w / max(1, $0.h) } ?? 1.5
            if let fw, let fh { return (fw, fh) }
            if let fw { return (fw, fw / ratio) }
            if let fh { return (fh * ratio, fh) }
            return (availW, availW / ratio)
        case "stack":
            let inW = (fixed(n.w, availW) ?? availW) - padW
            if n.dir == "h" {
                // widths first (fixed, natural, then flex share), then heights at those widths
                var widths = [Double](repeating: 0, count: n.children.count)
                var flex = [Double](repeating: 0, count: n.children.count)
                for (i, c) in n.children.enumerated() {
                    if let f = fixed(c.w, inW) { widths[i] = f }
                    else if isFlexChild(c, vertical: false) { flex[i] = c.flex ?? 1 }
                    else { widths[i] = natural(c, availW: inW).w }
                }
                let used = widths.reduce(0, +) + n.gap * Double(max(0, n.children.count - 1))
                let tf = flex.reduce(0, +)
                if tf > 0 { let unit = max(0, inW - used) / tf; for i in widths.indices where flex[i] > 0 { widths[i] = unit * flex[i] } }
                var tallest = 0.0
                for (i, c) in n.children.enumerated() { tallest = max(tallest, fixed(c.h, 0) ?? natural(c, availW: widths[i]).h) }
                let w = fixed(n.w, availW) ?? (tf > 0 ? availW : min(availW, used + padW))
                return (w, fixed(n.h, 0) ?? tallest + padH)
            }
            var mainSum = 0.0, cross = 0.0
            for (i, c) in n.children.enumerated() {
                let cn = natural(c, availW: inW)
                let cw = fixed(c.w, inW) ?? cn.w, ch = fixed(c.h, 0) ?? cn.h
                mainSum += isFlexChild(c, vertical: true) ? 0 : ch; cross = max(cross, cw)
                if i > 0 { mainSum += n.gap }
            }
            let w = fixed(n.w, availW) ?? (n.align == "stretch" ? availW : cross + padW)
            let h = fixed(n.h, 0) ?? (mainSum + padH)
            return (w, h)
        case "grid":
            let w = fixed(n.w, availW) ?? availW
            let g = gridMetrics(n, innerW: w - padW)
            let h = fixed(n.h, 0) ?? (g.rowHeights.reduce(0, +) + n.gap * Double(max(0, g.rowHeights.count - 1)) + padH)
            return (w, h)
        default:
            return (fixed(n.w, availW) ?? 0, fixed(n.h, 0) ?? 0)
        }
    }

    func isFlexChild(_ c: Node, vertical: Bool) -> Bool {
        let main = vertical ? c.h : c.w
        if case .fill? = main { return true }
        if fixed(main, 1) != nil { return false }
        if case .auto? = main { return false }
        if c.flex != nil { return true }
        return ["shape", "spacer", "layer"].contains(c.type)
    }

    // MARK: placement
    func place(_ n: Node, in r: Rect) {
        n.frame = r
        switch n.type {
        case "stack": placeStack(n, r)
        case "grid": placeGrid(n, r)
        case "layer": placeLayer(n, r)
        default: break
        }
    }

    func placeLayer(_ n: Node, _ r: Rect) {
        let inner = r.inset(n.padding)
        for c in n.children {
            let nat = natural(c, availW: inner.w)
            let w = fixed(c.w, inner.w) ?? nat.w
            let hNat = (c.type == "text" || c.type == "image") ? natural(c, availW: w).h : nat.h
            let h = fixed(c.h, inner.h) ?? hNat
            let x = inner.x + (fixed(c.x, inner.w) ?? 0), y = inner.y + (fixed(c.y, inner.h) ?? 0)
            place(c, in: Rect(x: x, y: y, w: w, h: h))
        }
    }

    func placeStack(_ n: Node, _ r: Rect) {
        let inner = r.inset(n.padding)
        let v = n.dir == "v"
        let mainLen = v ? inner.h : inner.w, crossLen = v ? inner.w : inner.h
        let kids = n.children
        var mains = [Double](repeating: 0, count: kids.count)
        var flex = [Double](repeating: 0, count: kids.count)
        // pass 1: main sizes
        for (i, c) in kids.enumerated() {
            let mainDim = v ? c.h : c.w
            let crossDim = v ? c.w : c.h
            if let f = fixed(mainDim, mainLen) { mains[i] = f }
            else if isFlexChild(c, vertical: v) { flex[i] = c.flex ?? 1 }
            else {
                let al = c.alignSelf ?? n.align
                let availW = v ? (fixed(crossDim, crossLen) ?? (al == "stretch" || c.type == "image" ? crossLen : crossLen)) : mainLen
                let nat = natural(c, availW: availW)
                mains[i] = v ? nat.h : nat.w
            }
            if let m = v ? c.minH : c.minW { mains[i] = max(mains[i], m) }
        }
        let gaps = n.gap * Double(max(0, kids.count - 1))
        let used = mains.reduce(0, +) + gaps
        let totalFlex = flex.reduce(0, +)
        var remaining = max(0, mainLen - used)
        if totalFlex > 0 {
            let unit = remaining / totalFlex
            for i in kids.indices where flex[i] > 0 { mains[i] = unit * flex[i] }
            remaining = 0
        }
        var cursor = v ? inner.y : inner.x
        var extraGap = 0.0
        switch n.justify {
        case "center": cursor += remaining / 2
        case "end": cursor += remaining
        case "between": if kids.count > 1 { extraGap = remaining / Double(kids.count - 1) }
        default: break
        }
        // pass 2: cross sizes + placement
        for (i, c) in kids.enumerated() {
            let al = c.alignSelf ?? n.align
            let crossDim = v ? c.w : c.h
            var cross: Double
            if let f = fixed(crossDim, crossLen) { cross = f }
            else if al == "stretch" { cross = crossLen }
            else {
                let nat = natural(c, availW: v ? crossLen : mains[i])
                cross = v ? nat.w : (c.type == "text" || c.type == "image" ? natural(c, availW: mains[i]).h : nat.h)
            }
            cross = min(cross, crossLen)
            var off = 0.0
            switch al { case "center": off = (crossLen - cross) / 2; case "end": off = crossLen - cross; default: break }
            let frame = v ? Rect(x: inner.x + off, y: cursor, w: cross, h: mains[i])
                          : Rect(x: cursor, y: inner.y + off, w: mains[i], h: cross)
            place(c, in: frame)
            cursor += mains[i] + n.gap + extraGap
        }
    }

    struct GridMetrics { var cols: Int; var cellW: Double; var rowHeights: [Double] }
    func gridMetrics(_ n: Node, innerW: Double) -> GridMetrics {
        let minCell = n.minCell ?? 360 * s
        let cols = max(1, n.cols ?? Int(floor((innerW + n.gap) / (minCell + n.gap))))
        let cellW = max(1, (innerW - n.gap * Double(cols - 1)) / Double(cols))
        var rows: [Double] = []
        var i = 0
        while i < n.children.count {
            let chunk = n.children[i..<min(i + cols, n.children.count)]
            let rh: Double
            if let f = fixed(n.rowHeight, 0) { rh = f }
            else { rh = chunk.map { fixed($0.h, 0) ?? natural($0, availW: cellW).h }.max() ?? 0 }
            rows.append(rh); i += cols
        }
        return GridMetrics(cols: cols, cellW: cellW, rowHeights: rows)
    }

    func placeGrid(_ n: Node, _ r: Rect) {
        let inner = r.inset(n.padding)
        var g = gridMetrics(n, innerW: inner.w)
        if case .fill? = n.rowHeight, !g.rowHeights.isEmpty {
            let each = max(0, (inner.h - n.gap * Double(g.rowHeights.count - 1)) / Double(g.rowHeights.count))
            g.rowHeights = g.rowHeights.map { _ in each }
        }
        var y = inner.y
        for (ri, rh) in g.rowHeights.enumerated() {
            for ci in 0..<g.cols {
                let idx = ri * g.cols + ci
                guard idx < n.children.count else { break }
                let c = n.children[idx]
                let w = min(g.cellW, fixed(c.w, g.cellW) ?? g.cellW)
                let h = min(rh, fixed(c.h, rh) ?? rh)
                place(c, in: Rect(x: inner.x + Double(ci) * (g.cellW + n.gap), y: y, w: w, h: h))
            }
            y += rh + n.gap
        }
    }

    // MARK: text fitting
    func fitText(_ n: Node) {
        if n.text != nil, let minSize = n.text?.autofitMin {
            var t = n.text!
            let w = max(1, n.frame.w - n.textInset.l - n.textInset.r)
            let h = n.frame.h - n.textInset.t - n.textInset.b
            var size = t.size
            func over(_ sz: Double) -> Bool {
                let m = TextMetrics.measure(t, size: sz, width: w)
                return m.h > h + 0.5 || (t.maxLines.map { m.lines > $0 } ?? false)
            }
            while size > minSize && over(size) { size = max(minSize, size * 0.95) }
            if abs(size - t.size) > 0.01 {
                for pi in t.paragraphs.indices { for ri in t.paragraphs[pi].indices { if let rs = t.paragraphs[pi][ri].size { t.paragraphs[pi][ri].size = rs * size / t.size } } }
                t.size = size; n.text = t
            }
        }
        n.children.forEach(fitText)
    }

    /// What each element sits on, for the contrast check: the slide, the fills of its containers, its own fill (if it carries text),
    /// and the fills of earlier siblings that paint underneath it (layers). A picture underneath makes the backdrop unknowable.
    func resolveBackdrop(_ n: Node, backdrop: RGBA, unknown: Bool = false) {
        var own = backdrop
        if let f = n.fill { let c = f.representative; own = c.a < 1 ? c.over(backdrop) : c }
        if n.opacity < 1, n.fill != nil { own = RGBA(r: own.r, g: own.g, b: own.b).over(backdrop) }
        n.bgBehind = (n.text != nil && n.fill != nil) ? own : backdrop
        n.bgUnknown = unknown && !(n.text != nil && n.fill != nil && (n.fill?.representative.a ?? 0) >= 1)
        for (i, c) in n.children.enumerated() {
            var b = own, unk = unknown
            let cx = c.frame.x + c.frame.w / 2, cy = c.frame.y + c.frame.h / 2
            for sib in n.children[..<i] where sib.frame.x <= cx && cx <= sib.frame.maxX && sib.frame.y <= cy && cy <= sib.frame.maxY {
                if sib.type == "image" { unk = true }
                else if let f = sib.fill { let col = f.representative; b = col.a < 1 ? col.over(b) : col; unk = false }
            }
            resolveBackdrop(c, backdrop: b, unknown: unk)
        }
    }
}
