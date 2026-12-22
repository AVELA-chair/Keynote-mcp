import Foundation

/// Turns the JSON deck spec into a typed DeckSpec. Every error names the exact JSON path.
struct DeckParser {
    var theme = Theme.defaults
    var scale = 1.0

    // MARK: entry
    static func parse(_ root: [String: Any]) throws -> DeckSpec {
        var p = DeckParser()
        // canvas
        var cw = 1920.0, ch = 1080.0
        if let c = root["canvas"] as? String {
            switch c.lowercased() {
            case "16:9", "wide", "widescreen": (cw, ch) = (1920, 1080)
            case "4:3", "standard": (cw, ch) = (1440, 1080)
            case "16:10": (cw, ch) = (1728, 1080)
            case "9:16", "vertical", "story": (cw, ch) = (1080, 1920)
            case "1:1", "square": (cw, ch) = (1080, 1080)
            case "4:5", "portrait": (cw, ch) = (1080, 1350)
            default: throw SpecError(path: "canvas", message: "unknown preset '\(c)'. Use 16:9, 4:3, 16:10, 9:16, 1:1, 4:5 or {\"width\":..,\"height\":..}")
            }
        } else if let c = root["canvas"] as? [String: Any] {
            cw = num(c["width"]) ?? cw; ch = num(c["height"]) ?? ch
            guard cw >= 320, ch >= 240, cw <= 8000, ch <= 8000 else { throw SpecError(path: "canvas", message: "width/height must be between 320x240 and 8000x8000") }
        }
        p.scale = min(cw, ch) / 1080
        try p.loadTheme(root["theme"] as? [String: Any] ?? [:])

        guard let rawSlides = root["slides"] as? [[String: Any]], !rawSlides.isEmpty else {
            throw SpecError(path: "slides", message: "must be a non-empty array of slide objects")
        }
        var slides: [SlideSpec] = []
        let margin = 96 * p.scale
        for (i, rs) in rawSlides.enumerated() {
            let path = "slides[\(i)]"
            let bg: Fill = try p.fill(rs["background"], path: path + ".background") ?? .solid(p.theme.colors["bg"] ?? RGBA(r: 1, g: 1, b: 1))
            let rootNode: Node
            if let lay = rs["layout"] as? [String: Any] {
                var l = lay; l["type"] = "stack"
                if l["padding"] == nil { l["padding"] = margin }
                l["children"] = rs["elements"] ?? rs["children"] ?? []
                l["x"] = 0; l["y"] = 0; l["w"] = cw; l["h"] = ch
                rootNode = try p.node(l, path: path + ".layout")
            } else {
                var l: [String: Any] = ["type": "layer", "x": 0, "y": 0, "w": cw, "h": ch]
                l["children"] = rs["elements"] ?? rs["children"] ?? []
                rootNode = try p.node(l, path: path)
            }
            slides.append(SlideSpec(index: i + 1, background: bg, notes: rs["notes"] as? String, root: rootNode, name: rs["name"] as? String))
        }
        return DeckSpec(title: (root["title"] as? String) ?? "Untitled", canvasW: cw, canvasH: ch, theme: p.theme, slides: slides)
    }

    // MARK: theme
    mutating func loadTheme(_ t: [String: Any]) throws {
        var colors: [String: String] = [:]
        if let pr = t["preset"] as? String {
            guard let pal = Theme.preset(pr) else { throw SpecError(path: "theme.preset", message: "unknown preset '\(pr)'. Use midnight, paper, ink or daylight.") }
            colors = pal
        } else { colors = Theme.preset("daylight") ?? [:] }
        for (k, v) in (t["colors"] as? [String: Any]) ?? [:] { if let s = v as? String { colors[k] = s } }
        for (k, v) in colors {
            guard let c = RGBA.parse(v) else { throw SpecError(path: "theme.colors.\(k)", message: "bad colour '\(v)'") }
            theme.colors[k] = c
        }
        if let f = t["fonts"] as? [String: Any] {
            if let h = f["heading"] as? String { theme.headingFont = h; theme.bodyFont = h }
            if let b = f["body"] as? String { theme.bodyFont = b }
        }
        for (k, v) in (t["sizes"] as? [String: Any]) ?? [:] { if let d = num(v) { theme.sizes[k] = d } }
        for (k, v) in (t["radius"] as? [String: Any]) ?? [:] { if let d = num(v) { theme.radius[k] = d } }
    }

    // MARK: primitives
    func color(_ v: Any?, path: String) throws -> RGBA? {
        guard let v, !(v is NSNull) else { return nil }
        guard let s = v as? String else { throw SpecError(path: path, message: "colour must be a string like \"#0B0D1A\" or \"$accent\"") }
        if s.hasPrefix("$") {
            let name = String(s.dropFirst())
            guard let c = theme.colors[name] else { throw SpecError(path: path, message: "unknown colour token '\(s)'. Known: \(theme.colors.keys.sorted().map { "$" + $0 }.joined(separator: ", "))") }
            return c
        }
        guard let c = RGBA.parse(s) else { throw SpecError(path: path, message: "bad colour '\(s)'. Use #RGB, #RRGGBB, #RRGGBBAA, clear or a $token") }
        return c
    }

    func fill(_ v: Any?, path: String) throws -> Fill? {
        guard let v, !(v is NSNull) else { return nil }
        if let d = v as? [String: Any] {
            guard let a = try color(d["from"], path: path + ".from"), let b = try color(d["to"], path: path + ".to") else {
                throw SpecError(path: path, message: "gradient needs \"from\" and \"to\" colours")
            }
            return .gradient(from: a, to: b, angle: num(d["angle"]) ?? 90)
        }
        guard let c = try color(v, path: path) else { return nil }
        return .solid(c)
    }

    func dim(_ v: Any?, path: String) throws -> Dim? {
        guard let v, !(v is NSNull) else { return nil }
        if let d = num(v) { return .pt(d * (v is NSNumber ? 1 : 1)) }
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            if t == "auto" { return .auto }
            if t == "fill" { return .fill }
            if t.hasSuffix("%"), let d = Double(t.dropLast()) { return .pct(d / 100) }
            if let d = Double(t) { return .pt(d) }
        }
        throw SpecError(path: path, message: "size must be a number of points, \"50%\", \"auto\" or \"fill\"")
    }

    func insets(_ v: Any?, path: String) throws -> Insets {
        guard let v else { return Insets() }
        if let d = num(v) { return Insets(t: d, r: d, b: d, l: d) }
        if let a = v as? [Any], let n = Optional(a.compactMap { num($0) }), n.count == a.count {
            switch n.count {
            case 1: return Insets(t: n[0], r: n[0], b: n[0], l: n[0])
            case 2: return Insets(t: n[0], r: n[1], b: n[0], l: n[1])
            case 4: return Insets(t: n[0], r: n[1], b: n[2], l: n[3])
            default: break
            }
        }
        throw SpecError(path: path, message: "padding must be a number, [vertical, horizontal] or [top, right, bottom, left]")
    }

    func fontSize(_ v: Any?, path: String, fallback: Double) throws -> Double {
        guard let v, !(v is NSNull) else { return fallback }
        if let d = num(v) { return d }
        if let s = v as? String {
            if let d = theme.sizes[s] { return d * scale }
            throw SpecError(path: path, message: "unknown size '\(s)'. Use a number or one of: \(theme.sizes.keys.sorted().joined(separator: ", "))")
        }
        throw SpecError(path: path, message: "size must be a number of points or a named size")
    }

    func font(_ v: Any?, heading: Bool) -> String {
        guard let s = v as? String else { return heading ? theme.headingFont : theme.bodyFont }
        switch s {
        case "heading", "$heading": return theme.headingFont
        case "body", "$body": return theme.bodyFont
        default: return s
        }
    }

    func radius(_ v: Any?, path: String) throws -> Double? {
        guard let v, !(v is NSNull) else { return nil }
        if let d = num(v) { return d * 1 }
        if let s = v as? String, let d = theme.radius[s] { return d * (s == "pill" ? 1 : scale) }
        throw SpecError(path: path, message: "radius must be points or one of: \(theme.radius.keys.sorted().joined(separator: ", "))")
    }

    // MARK: node
    func node(_ d: [String: Any], path: String) throws -> Node {
        var type = (d["type"] as? String)?.lowercased() ?? ""
        if type.isEmpty {
            if d["video"] != nil { type = "video" }
            else if d["image"] != nil { type = "image" }
            else if d["rows"] != nil { type = "table" }
            else if d["children"] != nil { type = "stack" }
            else if d["text"] != nil { type = "text" }
            else if d["shape"] != nil || d["fill"] != nil || d["stroke"] != nil { type = "shape" }
            else { throw SpecError(path: path, message: "can't tell what this element is. Give it a \"type\" (text, shape, image, stack, grid, layer, table, spacer) or a text/image/children/rows field.") }
        }
        if type == "box" || type == "card" || type == "row" || type == "column" || type == "vstack" || type == "hstack" {
            var d2 = d; d2["type"] = "stack"
            if type == "row" || type == "hstack" { d2["dir"] = "h" }
            if type == "column" || type == "vstack" { d2["dir"] = "v" }
            return try node(d2, path: path)
        }
        if type == "video" {
            guard let vp = (d["video"] ?? d["src"] ?? d["path"]) as? String else { throw SpecError(path: path + ".video", message: "video elements need a \"video\" file path (.mov, .mp4 or .m4v)") }
            var d2 = d; d2["type"] = "image"; d2["image"] = vp
            let n = try node(d2, path: path)
            n.imagePath = nil; n.videoPath = vp; n.fit = "contain"
            n.loop = (d["loop"] as? Bool) ?? true
            n.volume = Int(num(d["volume"] as Any) ?? 0)
            if n.aspect == nil { n.aspect = VideoInfo.aspect(Paths.normalize(vp)) }
            return n
        }
        if type == "table" { let t = try tableNode(d, path: path); t.anim = try AnimParser.parse(d["anim"] ?? d["animate"], path: path + ".anim"); return t }
        guard ["text", "shape", "image", "stack", "grid", "layer", "spacer"].contains(type) else {
            throw SpecError(path: path, message: "unknown type '\(type)'")
        }
        let n = Node(type: type, path: path)
        n.id = d["id"] as? String
        n.bleed = (d["bleed"] as? Bool) ?? false
        n.anim = try AnimParser.parse(d["anim"] ?? d["animate"], path: path + ".anim")
        n.x = try dim(d["x"], path: path + ".x"); n.y = try dim(d["y"], path: path + ".y")
        n.w = try dim(d["w"] ?? d["width"], path: path + ".w"); n.h = try dim(d["h"] ?? d["height"], path: path + ".h")
        n.flex = num(d["flex"])
        n.aspect = num(d["aspect"])
        n.minW = num(d["minW"]); n.minH = num(d["minH"])
        n.alignSelf = d["alignSelf"] as? String
        n.dir = ((d["dir"] ?? d["direction"]) as? String)?.lowercased().hasPrefix("h") == true ? "h" : "v"
        n.gap = (num(d["gap"]) ?? 0)
        n.padding = try insets(d["padding"], path: path + ".padding")
        n.align = (d["align"] as? String) ?? ((type == "stack" || type == "grid") ? "stretch" : "left")
        if type == "stack" || type == "grid" { n.align = (d["align"] as? String) ?? "stretch"; if !["start", "center", "end", "stretch"].contains(n.align) { throw SpecError(path: path + ".align", message: "container align must be start, center, end or stretch") } }
        n.justify = (d["justify"] as? String) ?? "start"
        n.cols = (d["cols"] ?? d["columns"]) as? Int
        n.minCell = num(d["minCell"])
        n.rowHeight = try dim(d["rowHeight"], path: path + ".rowHeight")
        // visuals
        n.fill = try fill(d["fill"], path: path + ".fill")
        n.stroke = try color(d["stroke"], path: path + ".stroke")
        n.strokeWidth = num(d["strokeWidth"]) ?? 1
        n.opacity = max(0, min(1, num(d["opacity"]) ?? 1))
        n.shadow = (d["shadow"] as? Bool) ?? false
        var shape = (d["shape"] as? String) ?? "rect"
        guard ["rect", "roundrect", "ellipse", "pill", "circle"].contains(shape.lowercased()) else {
            throw SpecError(path: path + ".shape", message: "unknown shape '\(shape)'. Use rect, roundRect, ellipse, pill or circle.")
        }
        shape = shape.lowercased()
        var r = try radius(d["radius"], path: path + ".radius") ?? 0
        if shape == "pill" { r = 9999; shape = "roundrect" }
        if shape == "circle" { shape = "ellipse"; n.aspect = n.aspect ?? 1 }
        if shape == "roundrect" && r == 0 { r = 20 * scale }
        if shape == "rect" && r > 0 { shape = "roundrect" }
        n.shape = shape; n.radius = r
        // children
        if let ch = d["children"] as? [Any] {
            for (i, c) in ch.enumerated() {
                guard let cd = c as? [String: Any] else { throw SpecError(path: "\(path).children[\(i)]", message: "must be an object") }
                n.children.append(try node(cd, path: "\(path).children[\(i)]"))
            }
        } else if d["children"] != nil { throw SpecError(path: path + ".children", message: "must be an array") }
        // text
        if d["text"] != nil || d["runs"] != nil { n.text = try textSpec(d, path: path) }
        n.textInset = n.padding
        // image
        if type == "image" {
            guard let ip = (d["image"] ?? d["src"] ?? d["path"]) as? String else { throw SpecError(path: path + ".image", message: "image elements need an \"image\" file path") }
            n.imagePath = ip
            n.fit = ((d["fit"] as? String) ?? "cover").lowercased()
            if !["cover", "contain"].contains(n.fit) { throw SpecError(path: path + ".fit", message: "fit must be cover or contain") }
            if let f = d["focus"] as? [Any], f.count == 2, let fx = num(f[0]), let fy = num(f[1]) { n.focus = (fx, fy) }
            n.alt = d["alt"] as? String
        }
        return n
    }

    // MARK: text
    func textSpec(_ d: [String: Any], path: String) throws -> TextSpec {
        let heading = (d["font"] as? String)?.contains("heading") == true || (d["role"] as? String) == "heading"
        let defColor = theme.colors["text"] ?? RGBA(r: 0.1, g: 0.1, b: 0.12)
        var t = TextSpec(font: font(d["font"], heading: heading), size: try fontSize(d["size"], path: path + ".size", fallback: theme.sizes["body"]! * scale), color: try color(d["color"], path: path + ".color") ?? defColor)
        let weight = ((d["weight"] as? String) ?? "").lowercased()
        t.bold = (d["bold"] as? Bool) ?? ["bold", "semibold", "heavy", "black"].contains(weight)
        t.italic = (d["italic"] as? Bool) ?? false
        t.align = (d["align"] as? String) ?? "left"
        if t.align == "centre" { t.align = "center" }
        guard ["left", "center", "right"].contains(t.align) else { throw SpecError(path: path + ".align", message: "text align must be left, center or right") }
        t.valign = ((d["valign"] as? String) ?? "top")
        guard ["top", "middle", "bottom"].contains(t.valign) else { throw SpecError(path: path + ".valign", message: "valign must be top, middle or bottom") }
        t.lineHeight = max(0.8, min(3, num(d["lineHeight"]) ?? (t.size >= 56 * scale ? 0.96 : 1.1)))
        t.tracking = num(d["tracking"]) ?? 0
        t.upper = (d["upper"] as? Bool) ?? false
        if let a = d["autofit"] as? Bool, a { t.autofitMin = t.size * 0.55 }
        else if let a = d["autofit"] as? [String: Any], let m = num(a["min"]) { t.autofitMin = m }
        else if let m = num(d["autofit"]) { t.autofitMin = m }
        t.maxLines = d["maxLines"] as? Int
        // content: string | [paragraph]; paragraph: string | [run]
        let raw = d["text"] ?? d["runs"]
        func run(_ v: Any, _ p: String) throws -> Run {
            if let s = v as? String { return Run(text: s) }
            guard let r = v as? [String: Any], let s = r["text"] as? String else { throw SpecError(path: p, message: "a run is a string or {\"text\":..,\"color\":..,\"bold\":..}") }
            return Run(text: s, color: try color(r["color"], path: p + ".color"), bold: r["bold"] as? Bool, italic: r["italic"] as? Bool, size: try r["size"].map { try fontSize($0, path: p + ".size", fallback: t.size) })
        }
        if let s = raw as? String {
            t.paragraphs = s.components(separatedBy: "\n").map { [Run(text: $0)] }
        } else if let arr = raw as? [Any] {
            if arr.allSatisfy({ ($0 is String) || ($0 is [String: Any]) }) && arr.contains(where: { $0 is [String: Any] }) {
                // a single paragraph of runs
                t.paragraphs = [try arr.enumerated().map { try run($0.element, "\(path).text[\($0.offset)]") }]
            } else {
                t.paragraphs = try arr.enumerated().map { (i, p) -> [Run] in
                    if let s = p as? String { return [Run(text: s)] }
                    if let runs = p as? [Any] { return try runs.enumerated().map { try run($0.element, "\(path).text[\(i)][\($0.offset)]") } }
                    if p is [String: Any] { return [try run(p, "\(path).text[\(i)]")] }
                    throw SpecError(path: "\(path).text[\(i)]", message: "paragraphs are strings or arrays of runs")
                }
            }
        } else if raw != nil { throw SpecError(path: path + ".text", message: "text must be a string or an array") }
        if t.upper { t.paragraphs = t.paragraphs.map { $0.map { var r = $0; r.text = r.text.uppercased(); return r } } }
        return t
    }

    // MARK: table (composed from stacks, so it uses the same layout engine)
    func tableNode(_ d: [String: Any], path: String) throws -> Node {
        guard let rows = d["rows"] as? [[Any]], !rows.isEmpty else { throw SpecError(path: path + ".rows", message: "table needs rows: [[\"a\",\"b\"],[...]]") }
        let cols = rows.map(\.count).max() ?? 0
        guard cols > 0 else { throw SpecError(path: path + ".rows", message: "rows are empty") }
        let rowH = num(d["rowHeight"]) ?? 64 * scale
        let pad = num(d["cellPadding"]) ?? 16 * scale
        let weights: [Double] = (d["colWidths"] as? [Any])?.compactMap { num($0) } ?? Array(repeating: 1, count: cols)
        guard weights.count == cols else { throw SpecError(path: path + ".colWidths", message: "need \(cols) column weights, got \(weights.count)") }
        let header = (d["header"] as? Bool) ?? true
        let zebra = (d["zebra"] as? Bool) ?? false
        let size = try fontSize(d["size"], path: path + ".size", fallback: theme.sizes["label"]! * scale)
        let txt = try color(d["color"], path: path + ".color") ?? theme.colors["text"] ?? RGBA(r: 0.1, g: 0.1, b: 0.1)
        let muted = try color(d["headerColor"], path: path + ".headerColor") ?? theme.colors["muted"] ?? txt
        let lineC = try color(d["lineColor"], path: path + ".lineColor") ?? theme.colors["line"] ?? RGBA(r: 0.85, g: 0.85, b: 0.85)
        let aligns = (d["colAlign"] as? [String]) ?? []
        let boldFirst = (d["boldFirstColumn"] as? Bool) ?? true
        let accentCol = (d["emphasisColumn"] as? Int)
        let table = Node(type: "stack", path: path)
        table.dir = "v"; table.align = "stretch"
        table.x = try dim(d["x"], path: path + ".x"); table.y = try dim(d["y"], path: path + ".y")
        table.w = try dim(d["w"] ?? d["width"], path: path + ".w"); table.h = .auto
        table.flex = num(d["flex"])
        table.fill = try fill(d["fill"], path: path + ".fill"); table.stroke = try color(d["stroke"], path: path + ".stroke")
        table.radius = try radius(d["radius"], path: path + ".radius") ?? 0
        table.shape = table.radius > 0 ? "roundrect" : "rect"
        table.padding = try insets(d["padding"], path: path + ".padding")
        for (ri, row) in rows.enumerated() {
            let isHead = header && ri == 0
            let r = Node(type: "stack", path: "\(path).rows[\(ri)]"); r.dir = "h"; r.h = .pt(rowH); r.align = "center"
            if zebra && !isHead && ri % 2 == 0 { r.fill = .solid(RGBA(r: lineC.r, g: lineC.g, b: lineC.b, a: 0.35)) }
            for c in 0..<cols {
                let cell = c < row.count ? "\(row[c])" : ""
                let t = Node(type: "text", path: "\(path).rows[\(ri)][\(c)]")
                t.w = .fill; t.flex = weights[c]; t.h = .fill
                var ts = TextSpec(font: isHead ? theme.bodyFont : theme.bodyFont, size: isHead ? size * 0.78 : size, color: isHead ? muted : (accentCol == c ? (theme.colors["accent"] ?? txt) : txt))
                ts.paragraphs = [[Run(text: isHead ? cell.uppercased() : cell)]]
                ts.bold = isHead || (boldFirst && c == 0) || accentCol == c
                ts.valign = "middle"; ts.align = c < aligns.count ? aligns[c] : "left"
                ts.tracking = isHead ? 1.2 : 0
                ts.autofitMin = size * 0.7
                ts.lineHeight = 1.1
                t.text = ts; t.textInset = Insets(t: 0, r: pad * 0.5, b: 0, l: pad * 0.5)
                r.children.append(t)
            }
            table.children.append(r)
            if ri < rows.count - 1 {
                let hair = Node(type: "shape", path: "\(path).hairline\(ri)")
                hair.h = .pt(max(1, scale)); hair.fill = .solid(lineC); table.children.append(hair)
            }
        }
        return table
    }
}

// MARK: helpers
func num(_ v: Any?) -> Double? {
    if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
}
