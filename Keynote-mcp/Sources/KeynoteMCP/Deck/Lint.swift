import Foundation
import ImageIO

struct Issue: Encodable {
    var level: String       // error | warn
    var slide: Int
    var element: String
    var message: String
}

/// A design critic: finds what a careful designer would catch by eye.
struct DeckLinter {
    let deck: DeckSpec

    func run() -> [Issue] {
        var issues: [Issue] = []
        let s = deck.scale
        let canvas = Rect(x: 0, y: 0, w: deck.canvasW, h: deck.canvasH)
        var fontsChecked = Set<String>()
        for slide in deck.slides {
            func add(_ level: String, _ n: Node, _ msg: String) { issues.append(Issue(level: level, slide: slide.index, element: n.id ?? n.path, message: msg)) }
            var leaves: [Node] = []
            var words = 0
            var animGrouped = false
            func walk(_ n: Node) {
                if n.type == "text" || n.type == "image" || (n.type == "shape" && n.text != nil) { leaves.append(n) }
                if n.frame.x < -1 || n.frame.y < -1 || n.frame.maxX > canvas.w + 1 || n.frame.maxY > canvas.h + 1 {
                    if n.type != "layer" && !(n.type == "shape" && n.children.isEmpty && n.text == nil && n.frame.w >= canvas.w - 2) {
                        add("error", n, "extends past the slide edge (frame x \(Int(n.frame.x)), y \(Int(n.frame.y)), w \(Int(n.frame.w)), h \(Int(n.frame.h)), slide \(Int(canvas.w))x\(Int(canvas.h)))")
                    }
                }
                if n.type == "image", let p = n.imagePath, ImageInfo.size(Paths.normalize(p)) == nil { add("error", n, "image not found or unreadable: \(p)") }
                if n.type == "image", n.radius > 0, let p = n.imagePath, p.lowercased().hasSuffix(".gif"),
                   let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: Paths.normalize(p)) as CFURL, nil), CGImageSourceGetCount(src) > 1 {
                    add("warn", n, "animated GIF: Keynote plays it as a movie and ignores rounded corners, so \"radius\" has no effect here")
                }
                if let v = n.videoPath {
                    if !FileManager.default.fileExists(atPath: Paths.normalize(v)) { add("error", n, "video not found: \(v)") }
                    else if !["mov", "mp4", "m4v"].contains((v as NSString).pathExtension.lowercased()) { add("error", n, "Keynote plays .mov, .mp4 and .m4v video; convert '\((v as NSString).lastPathComponent)' first") }
                }
                if let t = n.text {
                    words += t.plain.split { $0.isWhitespace }.count
                    if fontsChecked.insert(t.font).inserted && !TextMetrics.fontInstalled(t.font) {
                        add("warn", n, "font '\(t.font)' is not installed here; Keynote will substitute another and widths will change")
                    }
                    let inW = n.frame.w - n.textInset.l - n.textInset.r, inH = n.frame.h - n.textInset.t - n.textInset.b
                    let m = TextMetrics.measure(t, size: t.size, width: max(1, inW))
                    if m.h > inH + 2 { add("error", n, "text needs \(Int(m.h))pt of height but the box is \(Int(inH))pt. Shorten it, enlarge the box or add \"autofit\":true")  }
                    if let ml = t.maxLines, m.lines > ml { add("warn", n, "text runs \(m.lines) lines, over the maxLines of \(ml)") }
                    let pt = t.size / s
                    if pt < 14 { add("error", n, "type is \(Int(pt))pt (on a 1080-high slide). Below 14pt is unreadable when projected") }
                    else if pt < 22 { add("warn", n, "type is \(Int(pt))pt (on a 1080-high slide). Projected slides read best at 24pt or more") }
                    let fg = RGBA(r: t.color.r, g: t.color.g, b: t.color.b, a: t.color.a).over(n.bgBehind)
                    if n.bgUnknown { /* text over a picture: contrast can't be computed */ } else {
                    let cr = RGBA.contrast(fg, n.bgBehind)
                    let need = (pt >= 24 || (t.bold && pt >= 19)) ? 3.0 : 4.5
                    if cr < need { add(cr < 2.2 ? "error" : "warn", n, String(format: "contrast %.1f:1 against its background (needs %.1f:1)", cr, need)) }
                    }
                    let edge = 0.025 * min(canvas.w, canvas.h)
                    if !n.bleed, n.frame.x < edge || n.frame.y < edge || n.frame.maxX > canvas.w - edge || n.frame.maxY > canvas.h - edge {
                        if n.frame.x >= -1 && n.frame.maxX <= canvas.w + 1 { add("warn", n, "text sits within \(Int(edge))pt of the slide edge; leave a safe margin") }
                    }
                }
                let wasGrouped = animGrouped
                if n.anim != nil && animGrouped { add("warn", n, "anim is ignored here: an animated parent is grouped, so its children appear with it. Set \"group\": false on the parent to animate children one by one") }
                if let an = n.anim, !animGrouped {
                    let draws = n.text != nil || n.fill != nil || n.stroke != nil || n.shadow || n.type == "image"
                    if n.videoPath != nil { add("warn", n, "videos can't be animated here; the movie is added after import") }
                    else if n.children.isEmpty && !draws { add("warn", n, "anim has nothing to animate: this element draws nothing (give it a fill, text or an image)") }
                    if an.by == "paragraph" && (n.text?.paragraphs.count ?? 0) < 2 { add("warn", n, "by: paragraph needs text with two or more paragraphs (separate them with \\n); it will appear as one object") }
                    if an.group && !n.children.isEmpty { animGrouped = true }
                }
                n.children.forEach(walk)
                animGrouped = wasGrouped
            }
            walk(slide.root)
            for i in 0..<leaves.count {
                for j in (i + 1)..<leaves.count {
                    let a = leaves[i], b = leaves[j]
                    guard !(a.type == "image" && b.type == "image") else { continue }
                    if a.frame.intersects(b.frame) { add("error", b, "overlaps '\(a.id ?? a.path)'") }
                }
            }
            if words > 110 { issues.append(Issue(level: "warn", slide: slide.index, element: "slide", message: "\(words) words on one slide. Consider splitting it")) }
        }
        return issues
    }
}
