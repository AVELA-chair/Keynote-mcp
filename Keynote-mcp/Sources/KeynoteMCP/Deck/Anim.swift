import Foundation

/// An entrance animation on one element ("anim" in the deck spec).
struct AnimSpec {
    var effect = "fade"        // appear | fade | wipe | fly | zoom
    var on = "click"           // click | with | after
    var delay = 0.0            // seconds
    var duration = 0.5         // seconds
    var from = "left"          // left | right | top | bottom (wipe, fly)
    var group = true           // on a container: animate the whole card as one object
    var by = "all"             // all | paragraph (text: reveal one paragraph per step)
    var each = "click"         // paragraph mode: how paragraphs after the first start (click | with | after)
}

enum AnimParser {
    static let effects = ["appear", "fade", "wipe", "fly", "zoom", "blinds", "iris", "pivot", "flip", "drop", "spin", "pop", "expand"]
    static let aliases = ["move_in": "fly", "move": "fly", "grow": "zoom", "dissolve": "fade", "box": "iris", "bounce": "drop", "swivel": "pivot", "none": ""]

    static func parse(_ v: Any?, path: String) throws -> AnimSpec? {
        guard let v else { return nil }
        var a = AnimSpec()
        var d: [String: Any] = [:]
        if let s = v as? String { d["effect"] = s } else if let o = v as? [String: Any] { d = o }
        else if let b = v as? Bool { return b ? a : nil }
        else { throw SpecError(path: path, message: "anim must be an effect name like \"fade\" or an object like {\"effect\":\"fade\",\"on\":\"click\"}") }
        if let e = (d["effect"] as? String)?.lowercased() {
            let k = aliases[e] ?? e
            if k.isEmpty { return nil }
            guard effects.contains(k) else { throw SpecError(path: path + ".effect", message: "unknown effect '\(e)'. Use \(effects.joined(separator: ", ")).") }
            a.effect = k
        }
        if let o = ((d["on"] ?? d["trigger"] ?? d["start"]) as? String)?.lowercased().replacingOccurrences(of: " ", with: "_") {
            switch o {
            case "click", "on_click": a.on = "click"
            case "with", "with_previous", "together": a.on = "with"
            case "after", "after_previous", "auto": a.on = "after"
            default: throw SpecError(path: path + ".on", message: "unknown trigger '\(o)'. Use click, with (together with the previous one) or after (after the previous one finishes).")
            }
        }
        if let x = num(d["delay"]) { guard x >= 0, x <= 60 else { throw SpecError(path: path + ".delay", message: "delay is in seconds, 0 to 60") }; a.delay = x }
        if let x = num(d["duration"]) { guard x > 0, x <= 30 else { throw SpecError(path: path + ".duration", message: "duration is in seconds, above 0 and up to 30") }; a.duration = x }
        if let f = ((d["from"] ?? d["direction"]) as? String)?.lowercased() {
            switch f {
            case "left", "right": a.from = f
            case "top", "up": a.from = "top"
            case "bottom", "down": a.from = "bottom"
            default: throw SpecError(path: path + ".from", message: "from must be left, right, top or bottom")
            }
        }
        if let g = d["group"] as? Bool { a.group = g }
        if let b = (d["by"] ?? d["build"]) as? String {
            switch b.lowercased() {
            case "paragraph", "paragraphs", "bullet", "bullets", "line", "lines": a.by = "paragraph"
            case "all", "object", "all_at_once": a.by = "all"
            default: throw SpecError(path: path + ".by", message: "by must be all or paragraph")
            }
        }
        if let e = (d["each"] as? String)?.lowercased() {
            guard ["click", "with", "after"].contains(e) else { throw SpecError(path: path + ".each", message: "each must be click, with or after") }
            a.each = e
        }
        return a
    }
}

/// One animated shape on a slide, as the PPTX writer saw it.
struct AnimTarget { var spid: Int; var spec: AnimSpec; var kind: String; var para: Int? = nil }   // kind: sp | spText | pic | grp

enum AnimTiming {
    /// The <p:timing> element for a slide (empty string when nothing animates).
    static func xml(_ targets: [AnimTarget]) -> String {
        guard !targets.isEmpty else { return "" }
        var nid = 2
        func next() -> Int { nid += 1; return nid }
        struct Block { var start = 0; var items: [AnimTarget] = []; var end: Int { items.map { Int($0.spec.delay * 1000 + $0.spec.duration * 1000) }.max() ?? 0 } }
        var steps: [[Block]] = []
        for t in targets {
            if t.spec.on == "click" || steps.isEmpty { steps.append([Block(start: 0, items: [t])]) }
            else if t.spec.on == "with" { steps[steps.count - 1][steps[steps.count - 1].count - 1].items.append(t) }
            else { let last = steps[steps.count - 1].last!; steps[steps.count - 1].append(Block(start: last.start + last.end, items: [t])) }
        }
        var body = ""
        for (si, step) in steps.enumerated() {
            let outer = next()
            var blocks = ""
            for block in step {
                let bid = next(); var effects = ""
                for (ii, t) in block.items.enumerated() {
                    let node = ii == 0 ? (t.spec.on == "click" ? "clickEffect" : (t.spec.on == "after" ? "afterEffect" : "withEffect")) : "withEffect"
                    effects += effect(t, node: node, id: &nid)
                }
                blocks += "<p:par><p:cTn id=\"\(bid)\" fill=\"hold\"><p:stCondLst><p:cond delay=\"\(block.start)\"/></p:stCondLst><p:childTnLst>\(effects)</p:childTnLst></p:cTn></p:par>"
            }
            let auto = si == 0 && step[0].items[0].spec.on != "click"
            let cond = auto ? "<p:cond delay=\"indefinite\"/><p:cond evt=\"onBegin\" delay=\"0\"><p:tn val=\"2\"/></p:cond>" : "<p:cond delay=\"indefinite\"/>"
            body += "<p:par><p:cTn id=\"\(outer)\" fill=\"hold\"><p:stCondLst>\(cond)</p:stCondLst><p:childTnLst>\(blocks)</p:childTnLst></p:cTn></p:par>"
        }
        var seen = Set<Int>(), bld = ""
        for t in targets where (t.kind == "sp" || t.kind == "spText") && !seen.contains(t.spid) {
            seen.insert(t.spid)
            bld += "<p:bldP spid=\"\(t.spid)\" grpId=\"0\"\(t.kind == "sp" ? " animBg=\"1\"" : "")\(t.para != nil ? " build=\"p\"" : "")/>"
        }
        let bldLst = bld.isEmpty ? "" : "<p:bldLst>\(bld)</p:bldLst>"
        return "<p:timing><p:tnLst><p:par><p:cTn id=\"1\" dur=\"indefinite\" restart=\"never\" nodeType=\"tmRoot\"><p:childTnLst><p:seq concurrent=\"1\" nextAc=\"seek\"><p:cTn id=\"2\" dur=\"indefinite\" nodeType=\"mainSeq\"><p:childTnLst>\(body)</p:childTnLst></p:cTn><p:prevCondLst><p:cond evt=\"onPrev\" delay=\"0\"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:prevCondLst><p:nextCondLst><p:cond evt=\"onNext\" delay=\"0\"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:nextCondLst></p:seq></p:childTnLst></p:cTn></p:par></p:tnLst>\(bldLst)</p:timing>"
    }

    private static func effect(_ t: AnimTarget, node: String, id nid: inout Int) -> String {
        func next() -> Int { nid += 1; return nid }
        let a = t.spec, ms = max(1, Int(a.duration * 1000)), sp = t.spid
        let tgt = t.para.map { "<p:tgtEl><p:spTgt spid=\"\(sp)\"><p:txEl><p:pRg st=\"\($0)\" end=\"\($0)\"/></p:txEl></p:spTgt></p:tgtEl>" } ?? "<p:tgtEl><p:spTgt spid=\"\(sp)\"/></p:tgtEl>"
        var preset = 1, sub = 0
        var kids = "<p:set><p:cBhvr><p:cTn id=\"\(next())\" dur=\"1\" fill=\"hold\"><p:stCondLst><p:cond delay=\"0\"/></p:stCondLst></p:cTn>\(tgt)<p:attrNameLst><p:attrName>style.visibility</p:attrName></p:attrNameLst></p:cBhvr><p:to><p:strVal val=\"visible\"/></p:to></p:set>"
        func fx(_ filter: String) -> String { "<p:animEffect transition=\"in\" filter=\"\(filter)\"><p:cBhvr><p:cTn id=\"\(next())\" dur=\"\(ms)\"/>\(tgt)</p:cBhvr></p:animEffect>" }
        func move(_ attr: String, _ from: String, _ to: String) -> String {
            "<p:anim calcmode=\"lin\" valueType=\"num\"><p:cBhvr additive=\"base\"><p:cTn id=\"\(next())\" dur=\"\(ms)\" fill=\"hold\"/>\(tgt)<p:attrNameLst><p:attrName>\(attr)</p:attrName></p:attrNameLst></p:cBhvr><p:tavLst><p:tav tm=\"0\"><p:val><p:strVal val=\"\(from)\"/></p:val></p:tav><p:tav tm=\"100000\"><p:val><p:strVal val=\"\(to)\"/></p:val></p:tav></p:tavLst></p:anim>"
        }
        switch a.effect {
        case "fade": preset = 10; kids += fx("fade")
        case "wipe":
            preset = 22
            let m = ["left": (8, "wipe(left)"), "right": (2, "wipe(right)"), "top": (1, "wipe(up)"), "bottom": (4, "wipe(down)")][a.from] ?? (8, "wipe(left)")
            sub = m.0; kids += fx(m.1)
        case "fly":
            preset = 2
            switch a.from {
            case "right": sub = 2; kids += move("ppt_x", "1+#ppt_w/2", "#ppt_x") + move("ppt_y", "#ppt_y", "#ppt_y")
            case "top": sub = 1; kids += move("ppt_x", "#ppt_x", "#ppt_x") + move("ppt_y", "0-#ppt_h/2", "#ppt_y")
            case "bottom": sub = 4; kids += move("ppt_x", "#ppt_x", "#ppt_x") + move("ppt_y", "1+#ppt_h/2", "#ppt_y")
            default: sub = 8; kids += move("ppt_x", "0-#ppt_w/2", "#ppt_x") + move("ppt_y", "#ppt_y", "#ppt_y")
            }
        case "zoom":
            preset = 53; sub = 16
            kids += move("ppt_w", "0", "#ppt_w") + move("ppt_h", "0", "#ppt_h") + fx("fade")
        case "blinds": preset = 3; sub = 10; kids += fx("blinds(horizontal)")
        case "iris": preset = 4; sub = 16; kids += fx("box(in)")
        case "pivot": preset = 15; kids += fx("fade")
        case "flip": preset = 17; kids += fx("fade")
        case "drop": preset = 26; kids += fx("fade")
        case "spin": preset = 31; kids += fx("fade")
        case "pop": preset = 41; kids += fx("fade")
        case "expand": preset = 50; kids += fx("fade")
        default: break
        }
        return "<p:par><p:cTn id=\"\(next())\" presetID=\"\(preset)\" presetClass=\"entr\" presetSubtype=\"\(sub)\" fill=\"hold\"\(t.kind == "grp" || t.kind == "pic" ? "" : " grpId=\"0\"") nodeType=\"\(node)\"><p:stCondLst><p:cond delay=\"\(Int(a.delay * 1000))\"/></p:stCondLst><p:childTnLst>\(kids)</p:childTnLst></p:cTn></p:par>"
    }
}
