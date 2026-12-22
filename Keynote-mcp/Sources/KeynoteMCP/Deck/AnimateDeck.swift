import Foundation

/// Adds click-by-click entrance animations to a deck that already exists as .pptx.
/// Titles stay on screen; a card animates with everything on it; a number or bullet animates with its text.
/// The timing markup comes from AnimTiming, the same writer build_deck uses.
enum AnimateDeck {
    struct Options {
        var spec = AnimSpec()
        var keepTop = 0.2          // anything starting in this top fraction of the slide is a title/header and stays
        var replace = false        // replace animations a slide already has
    }
    struct SlideReport { var index: Int; var steps: Int; var skipped: String? = nil }

    private struct Item {
        var el: XMLElement
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
        var tag: String
        var text = ""
        var placeholder: String? = nil     // placeholder type; non-nil means it cannot be grouped
        var placed = false                 // false: position is inherited from the layout
        var fontSize = 0.0                 // largest size named in the shape, in points (0 = inherited)
        var cx: Double { x + w / 2 }
        var cy: Double { y + h / 2 }
        var area: Double { w * h }
        var isBox: Bool { tag == "p:sp" && text.isEmpty && placeholder == nil }
        func holds(_ o: Item) -> Bool { o.cx >= x && o.cx <= x + w && o.cy >= y && o.cy <= y + h }
    }

    // MARK: XML helpers
    private static func child(_ e: XMLElement, _ name: String) -> XMLElement? { e.elements(forName: name).first }
    private static func path(_ e: XMLElement, _ names: [String]) -> XMLElement? { names.reduce(Optional(e)) { cur, n in cur.flatMap { child($0, n) } } }
    private static func attr(_ e: XMLElement, _ name: String) -> String? { e.attribute(forName: name)?.stringValue }
    private static func descendants(_ e: XMLElement, _ name: String) -> [XMLElement] {
        (e.children ?? []).compactMap { $0 as? XMLElement }.flatMap { ($0.name == name ? [$0] : []) + descendants($0, name) }
    }

    private static func item(_ el: XMLElement) -> Item? {
        guard let tag = el.name, ["p:sp", "p:pic", "p:grpSp", "p:graphicFrame", "p:cxnSp"].contains(tag) else { return nil }
        if !descendants(el, "a:videoFile").isEmpty || !descendants(el, "a:audioFile").isEmpty { return nil }   // media cannot be animated
        var it = Item(el: el, tag: tag)
        let xfrm: XMLElement?
        switch tag {
        case "p:grpSp": xfrm = path(el, ["p:grpSpPr", "a:xfrm"])
        case "p:graphicFrame": xfrm = child(el, "p:xfrm")
        default: xfrm = path(el, ["p:spPr", "a:xfrm"])
        }
        if let f = xfrm, let off = child(f, "a:off"), let ext = child(f, "a:ext") {
            it.x = Double(attr(off, "x") ?? "") ?? 0; it.y = Double(attr(off, "y") ?? "") ?? 0
            it.w = Double(attr(ext, "cx") ?? "") ?? 0; it.h = Double(attr(ext, "cy") ?? "") ?? 0
            it.placed = true
        }
        if let ph = descendants(el, "p:ph").first, tag != "p:grpSp" { it.placeholder = attr(ph, "type") ?? "body" }
        it.text = descendants(el, "a:t").compactMap { $0.stringValue }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        it.fontSize = (descendants(el, "a:rPr") + descendants(el, "a:defRPr")).compactMap { Double(attr($0, "sz") ?? "") }.max().map { $0 / 100 } ?? 0
        return it
    }

    // MARK: what animates, and in what order
    /// Each unit is one click. Indices into `items`.
    private static func plan(_ items: [Item], width: Double, height: Double, keepTop: Double) -> [[Int]] {
        let titles: Set<String> = ["title", "ctrTitle", "dt", "ftr", "sldNum", "hdr"]
        var body: [Int] = []
        for (i, it) in items.enumerated() {
            if let ph = it.placeholder, titles.contains(ph) { continue }
            if it.placed {
                if it.w >= width * 0.95 || it.h >= height * 0.9 { continue }        // backgrounds and full-height panels
                if it.y < height * keepTop { continue }                             // header band
            }
            body.append(i)
        }
        // Covers and section slides have no heading up top: keep their biggest line on screen as the title.
        let headed = items.contains { it in
            if let ph = it.placeholder, titles.contains(ph), !it.text.isEmpty { return true }
            return it.placed && it.y < height * keepTop && it.fontSize >= height / 12700 * 0.03 && it.text.contains(where: { $0.isLetter })
        }
        let words = body.filter { items[$0].text.contains(where: { $0.isLetter }) }       // emoji and numbers are not titles
        if !headed, let biggest = words.map({ items[$0].fontSize }).max(), biggest > 0 {
            let top = words.filter { items[$0].fontSize == biggest }
            if top.count <= 2 { body.removeAll { top.contains($0) } }
        }
        var used = Set<Int>(), units: [[Int]] = []
        // cards: a textless shape and everything whose centre is inside it, largest first
        let boxes = body.filter { items[$0].isBox && items[$0].w > width * 0.05 && items[$0].h > height * 0.05 }
            .sorted { items[$0].area > items[$1].area }
        for b in boxes where !used.contains(b) {
            let inside = body.filter { $0 != b && !used.contains($0) && items[$0].placed && items[$0].placeholder == nil
                && items[b].holds(items[$0]) && items[$0].area < items[b].area }
            if inside.isEmpty { continue }
            let members = body.filter { $0 == b || inside.contains($0) }            // keeps z-order
            used.formUnion(members); units.append(members)
        }
        // a small mark (number badge, bullet) and the text beside it
        let mark = height * 0.11
        for m in body where !used.contains(m) && items[m].placed && items[m].text.count <= 3 && items[m].w <= mark && items[m].h <= mark && items[m].placeholder == nil {
            let near = body.first { t in
                t != m && !used.contains(t) && items[t].placeholder == nil && items[t].text.count > 3
                    && items[t].x > items[m].x && items[t].x - (items[m].x + items[m].w) < width * 0.045
                    && abs(items[t].cy - items[m].cy) < height * 0.05
            }
            if let t = near { used.insert(m); used.insert(t); units.append(body.filter { $0 == m || $0 == t }) }
        }
        // everything else on its own, except empty decoration
        for i in body where !used.contains(i) {
            let it = items[i]
            if it.text.isEmpty && (it.tag == "p:sp" || it.tag == "p:cxnSp") { continue }
            units.append([i])
        }
        // reading order: rows from the top, left to right within a row; unplaced placeholders last
        let row = height * 0.06
        func key(_ u: [Int]) -> (Int, Double) {
            let placed = u.filter { items[$0].placed }
            guard !placed.isEmpty else { return (Int.max, Double(u[0])) }
            return (Int((placed.map { items[$0].y }.min()! / row).rounded()), placed.map { items[$0].x }.min()!)
        }
        return units.sorted { key($0) < key($1) }
    }

    /// Wraps the members of one unit in a group so they build as one object. Returns the element to animate.
    private static func group(_ members: [Item], id: Int) throws -> XMLElement {
        if members.count == 1 { return members[0].el }
        let x = members.map { $0.x }.min()!, y = members.map { $0.y }.min()!
        let w = members.map { $0.x + $0.w }.max()! - x, h = members.map { $0.y + $0.h }.max()! - y
        func e(_ name: String, _ attrs: [(String, String)] = [], _ kids: [XMLElement] = []) -> XMLElement {
            let n = XMLElement(name: name)
            for (k, v) in attrs { n.addAttribute(XMLNode.attribute(withName: k, stringValue: v) as! XMLNode) }
            kids.forEach { n.addChild($0) }
            return n
        }
        func pt(_ name: String, _ a: Double, _ b: Double, _ ka: String, _ kb: String) -> XMLElement { e(name, [(ka, String(Int(a))), (kb, String(Int(b)))]) }
        let g = e("p:grpSp", [], [
            e("p:nvGrpSpPr", [], [e("p:cNvPr", [("id", "\(id)"), ("name", "Build \(id)")]), e("p:cNvGrpSpPr"), e("p:nvPr")]),
            e("p:grpSpPr", [], [e("a:xfrm", [], [pt("a:off", x, y, "x", "y"), pt("a:ext", w, h, "cx", "cy"), pt("a:chOff", x, y, "x", "y"), pt("a:chExt", w, h, "cx", "cy")])])
        ])
        let first = members[0].el
        guard let parent = first.parent as? XMLElement else { throw KeynoteMCPError("Unexpected slide structure: a shape has no parent.") }
        parent.insertChild(g, at: first.index)
        for m in members { m.el.detach(); g.addChild(m.el) }
        return g
    }

    // MARK: one slide
    private static func animate(slide url: URL, width: Double, height: Double, options o: Options) throws -> (steps: Int, skipped: String?) {
        let doc: XMLDocument
        do { doc = try XMLDocument(contentsOf: url, options: [.nodePreserveAll]) } catch { throw KeynoteMCPError("Could not read \(url.lastPathComponent): \(error.localizedDescription)") }
        guard let root = doc.rootElement(), let tree = path(root, ["p:cSld", "p:spTree"]) else { return (0, "no shape tree") }
        let old = root.elements(forName: "p:timing")
        if !old.isEmpty && !o.replace { return (0, "already animated") }
        old.forEach { $0.detach() }

        let items = (tree.children ?? []).compactMap { $0 as? XMLElement }.compactMap { item($0) }
        var nextID = (descendants(root, "p:cNvPr").compactMap { Int(attr($0, "id") ?? "") }.max() ?? 1) + 1
        var targets: [AnimTarget] = []
        for unit in plan(items, width: width, height: height, keepTop: o.keepTop) {
            let members = unit.map { items[$0] }
            let el = try group(members, id: nextID); nextID += 1
            guard let spid = descendants(el, "p:cNvPr").first.flatMap({ Int(attr($0, "id") ?? "") }) else { continue }
            let kind: String
            switch el.name {
            case "p:grpSp": kind = "grp"
            case "p:sp": kind = members[0].text.isEmpty ? "sp" : "spText"
            default: kind = "pic"
            }
            targets.append(AnimTarget(spid: spid, spec: o.spec, kind: kind))
        }

        // p:timing goes after p:transition and before p:extLst
        let ext = root.elements(forName: "p:extLst").first
        ext?.detach()
        var xml = doc.xmlString(options: [.nodePreserveAll])
        let tail = AnimTiming.xml(targets) + (ext?.xmlString(options: [.nodePreserveAll]) ?? "")
        guard let close = xml.range(of: "</p:sld>", options: .backwards) else { throw KeynoteMCPError("Unexpected slide XML in \(url.lastPathComponent).") }
        xml.insert(contentsOf: tail, at: close.lowerBound)
        try xml.write(to: url, atomically: true, encoding: .utf8)
        return (targets.count, nil)
    }

    // MARK: whole deck
    private static func run(_ exe: String, _ args: [String], cwd: URL? = nil) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw KeynoteMCPError("\((exe as NSString).lastPathComponent) failed (status \(p.terminationStatus)). Is the input a valid .pptx?") }
    }

    private static func captures(_ pattern: String, _ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    /// Writes an animated copy of `input` (.pptx) to `output` (.pptx). The input is not changed.
    static func animate(input: String, output: String, options: Options) throws -> [SlideReport] {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("kmcp-anim-" + UUID().uuidString.prefix(8).lowercased())
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try run("/usr/bin/unzip", ["-q", "-o", input, "-d", dir.path])

        func read(_ rel: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(rel), encoding: .utf8) }
        guard let pres = try? read("ppt/presentation.xml"), let rels = try? read("ppt/_rels/presentation.xml.rels") else {
            throw KeynoteMCPError("Not a PowerPoint presentation: ppt/presentation.xml is missing.")
        }
        let size = captures("<p:sldSz[^>]*\\scx=\"(\\d+)\"", pres) + captures("<p:sldSz[^>]*\\scy=\"(\\d+)\"", pres)
        guard size.count == 2, let width = Double(size[0]), let height = Double(size[1]) else { throw KeynoteMCPError("The presentation has no slide size.") }
        var targetByID: [String: String] = [:]
        for tag in captures("(<Relationship\\s[^>]*>)", rels) {
            if let id = captures("\\sId=\"([^\"]+)\"", tag).first, let t = captures("\\sTarget=\"([^\"]+)\"", tag).first { targetByID[id] = t }
        }

        var reports: [SlideReport] = []
        for (i, rid) in captures("<p:sldId\\s[^>]*r:id=\"([^\"]+)\"", pres).enumerated() {
            guard let target = targetByID[rid] else { continue }
            let rel = target.hasPrefix("/") ? String(target.dropFirst()) : "ppt/" + target
            let r = try animate(slide: dir.appendingPathComponent(rel), width: width, height: height, options: options)
            reports.append(SlideReport(index: i + 1, steps: r.steps, skipped: r.skipped))
        }

        let packed = dir.appendingPathExtension("pptx")
        defer { try? fm.removeItem(at: packed) }
        try run("/usr/bin/zip", ["-q", "-X", "-r", packed.path, "."], cwd: dir)
        try? fm.removeItem(atPath: output)
        try fm.copyItem(atPath: packed.path, toPath: output)
        return reports
    }
}
