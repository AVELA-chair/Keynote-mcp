import Foundation

/// Writes a styled .pptx natively. Keynote imports it with exact fills, rounded corners, gradients and shadows,
/// which its own scripting interface cannot create. Speaker notes are added later inside Keynote
/// (a notes part in the package makes Keynote refuse the import).
struct PPTXWriter {
    let deck: DeckSpec
    private let emu = 12700.0

    private func e(_ v: Double) -> Int { Int((v * emu).rounded()) }
    private func esc(_ s: String) -> String {
        var o = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": o += "&amp;"; case "<": o += "&lt;"; case ">": o += "&gt;"; case "\"": o += "&quot;"
            default:
                // drop characters XML 1.0 forbids
                if u.value == 9 || u.value == 10 || u.value == 13 || u.value >= 32 { o.unicodeScalars.append(u) }
            }
        }
        return o
    }

    // MARK: package
    func build(images: [String: Imaging.Output]) throws -> Data {
        var zip = ZipWriter()
        var imageNames: [String: String] = [:]   // node path -> media file name
        var n = 0
        for (key, out) in images.sorted(by: { $0.key < $1.key }) { n += 1; let name = "image\(n).\(out.ext)"; imageNames[key] = name; zip.add("ppt/media/" + name, out.data) }

        var ct = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Default Extension="gif" ContentType="image/gif"/><Default Extension="jpg" ContentType="image/jpeg"/><Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/><Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/><Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/><Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
        """
        for s in deck.slides { ct += "<Override PartName=\"/ppt/slides/slide\(s.index).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>" }
        ct += "</Types>"
        zip.add("[Content_Types].xml", ct)
        zip.add("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/></Relationships>
        """)
        var sldIds = "", presRels = "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/><Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"theme/theme1.xml\"/>"
        for s in deck.slides {
            sldIds += "<p:sldId id=\"\(255 + s.index)\" r:id=\"rId\(s.index + 2)\"/>"
            presRels += "<Relationship Id=\"rId\(s.index + 2)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\(s.index).xml\"/>"
        }
        zip.add("ppt/presentation.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst>\(sldIds)</p:sldIdLst><p:sldSz cx="\(e(deck.canvasW))" cy="\(e(deck.canvasH))"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """)
        zip.add("ppt/_rels/presentation.xml.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(presRels)</Relationships>")
        zip.add("ppt/slideMasters/slideMaster1.xml", Self.master)
        zip.add("ppt/slideMasters/_rels/slideMaster1.xml.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/><Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"../theme/theme1.xml\"/></Relationships>")
        zip.add("ppt/slideLayouts/slideLayout1.xml", Self.layout)
        zip.add("ppt/slideLayouts/_rels/slideLayout1.xml.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>")
        zip.add("ppt/theme/theme1.xml", Self.theme(deck.theme))

        for s in deck.slides {
            var ctx = SlideCtx(imageNames: imageNames, meta: images)
            let xml = slideXML(s, &ctx)
            zip.add("ppt/slides/slide\(s.index).xml", xml)
            var rels = "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>"
            for (rid, target) in ctx.rels { rels += "<Relationship Id=\"\(rid)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"../media/\(target)\"/>" }
            zip.add("ppt/slides/_rels/slide\(s.index).xml.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rels)</Relationships>")
        }
        return zip.finish()
    }

    // MARK: slide
    struct SlideCtx { var imageNames: [String: String]; var meta: [String: Imaging.Output] = [:]; var nextId = 2; var anims: [AnimTarget] = []; var inGroup = false; var rels: [(String, String)] = []; var relCount = 1
        mutating func id() -> Int { nextId += 1; return nextId }
        mutating func rel(_ target: String) -> String { relCount += 1; let r = "rId\(relCount)"; rels.append((r, target)); return r } }

    func slideXML(_ s: SlideSpec, _ ctx: inout SlideCtx) -> String {
        var shapes = ""
        emit(s.root, &shapes, &ctx, slide: s)
        let timing = AnimTiming.xml(ctx.anims)
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:bg><p:bgPr>\(fillXML(s.background, opacity: 1))<a:effectLst/></p:bgPr></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\(shapes)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>\(timing)</p:sld>
        """
    }

    func colorXML(_ c: RGBA, opacity: Double) -> String {
        let a = c.a * opacity
        return "<a:srgbClr val=\"\(c.hex)\">" + (a < 0.999 ? "<a:alpha val=\"\(Int((a * 100_000).rounded()))\"/>" : "") + "</a:srgbClr>"
    }

    func fillXML(_ f: Fill?, opacity: Double) -> String {
        guard let f else { return "<a:noFill/>" }
        switch f {
        case .solid(let c): return c.a * opacity <= 0.001 ? "<a:noFill/>" : "<a:solidFill>\(colorXML(c, opacity: opacity))</a:solidFill>"
        case .gradient(let a, let b, let ang):
            return "<a:gradFill rotWithShape=\"1\"><a:gsLst><a:gs pos=\"0\">\(colorXML(a, opacity: opacity))</a:gs><a:gs pos=\"100000\">\(colorXML(b, opacity: opacity))</a:gs></a:gsLst><a:lin ang=\"\(Int((ang * 60000).rounded()))\" scaled=\"0\"/></a:gradFill>"
        }
    }

    private func geometry(_ n: Node) -> String {
        switch n.shape {
        case "ellipse": return "<a:prstGeom prst=\"ellipse\"><a:avLst/></a:prstGeom>"
        case "roundrect":
            let m = max(1, min(n.frame.w, n.frame.h))
            let adj = Int(min(50000, max(0, n.radius / m * 100_000)))
            return "<a:prstGeom prst=\"roundRect\"><a:avLst><a:gd name=\"adj\" fmla=\"val \(adj)\"/></a:avLst></a:prstGeom>"
        default: return "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"
        }
    }

    private func xfrm(_ r: Rect) -> String { "<a:xfrm><a:off x=\"\(e(r.x))\" y=\"\(e(r.y))\"/><a:ext cx=\"\(max(1, e(r.w)))\" cy=\"\(max(1, e(r.h)))\"/></a:xfrm>" }

    private func hasVisual(_ n: Node) -> Bool { n.fill != nil || n.stroke != nil || n.shadow }

    private func emit(_ n: Node, _ out: inout String, _ ctx: inout SlideCtx, slide: SlideSpec) {
        // an animated container becomes one group, so the whole card appears together
        if let a = n.anim, !ctx.inGroup, a.group, !n.children.isEmpty {
            let gid = ctx.id()
            ctx.anims.append(AnimTarget(spid: gid, spec: a, kind: "grp"))
            ctx.inGroup = true
            var inner = ""
            emitBody(n, &inner, &ctx, slide: slide)
            ctx.inGroup = false
            let f = n.frame, x = "<a:off x=\"\(e(f.x))\" y=\"\(e(f.y))\"/><a:ext cx=\"\(max(1, e(f.w)))\" cy=\"\(max(1, e(f.h)))\"/>"
            out += "<p:grpSp><p:nvGrpSpPr><p:cNvPr id=\"\(gid)\" name=\"\(esc(n.id ?? "group \(n.path)"))\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm>\(x)<a:chOff x=\"\(e(f.x))\" y=\"\(e(f.y))\"/><a:chExt cx=\"\(max(1, e(f.w)))\" cy=\"\(max(1, e(f.h)))\"/></a:xfrm></p:grpSpPr>\(inner)</p:grpSp>"
            return
        }
        emitBody(n, &out, &ctx, slide: slide)
    }

    private func emitBody(_ n: Node, _ out: inout String, _ ctx: inout SlideCtx, slide: SlideSpec) {
        let name = esc(n.id ?? "\(n.type) \(n.path)")
        switch n.type {
        case "image":
            guard let file = ctx.imageNames[n.path] else { break }
            let rid = ctx.rel(file)
            let id = ctx.id()
            if let a = n.anim, !ctx.inGroup { ctx.anims.append(AnimTarget(spid: id, spec: a, kind: "pic")) }
            let m = ctx.meta[n.path]
            var fr = n.frame
            if let m, m.animated { fr = Rect(x: n.frame.x + m.inner.x * n.frame.w, y: n.frame.y + m.inner.y * n.frame.h, w: m.inner.w * n.frame.w, h: m.inner.h * n.frame.h) }
            let src = (m?.animated == true && (m!.crop.l + m!.crop.t + m!.crop.r + m!.crop.b) > 0) ? "<a:srcRect l=\"\(Int(m!.crop.l * 100_000))\" t=\"\(Int(m!.crop.t * 100_000))\" r=\"\(Int(m!.crop.r * 100_000))\" b=\"\(Int(m!.crop.b * 100_000))\"/>" : ""
            var geom = "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"
            if let m, m.animated, m.radius > 0.5 { geom = "<a:prstGeom prst=\"roundRect\"><a:avLst><a:gd name=\"adj\" fmla=\"val \(Int(min(50_000, m.radius / max(1, min(fr.w, fr.h)) * 100_000)))\"/></a:avLst></a:prstGeom>" }
            out += "<p:pic><p:nvPicPr><p:cNvPr id=\"\(id)\" name=\"\(name)\" descr=\"\(esc(n.alt ?? ""))\"/><p:cNvPicPr><a:picLocks noChangeAspect=\"1\"/></p:cNvPicPr><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed=\"\(rid)\">\(n.opacity < 1 ? "<a:alphaModFix amt=\"\(Int(n.opacity * 100_000))\"/>" : "")</a:blip>\(src)<a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>\(xfrm(fr))\(geom)\(n.shadow ? shadowXML() : "")</p:spPr></p:pic>"
        case "text", "shape", "stack", "grid", "layer", "spacer":
            let isTextBox = n.type == "text" && !hasVisual(n)
            if n.text != nil || hasVisual(n) {
                let id = ctx.id()
                if let a = n.anim, !ctx.inGroup {
                    let count = n.text?.paragraphs.count ?? 0
                    if a.by == "paragraph" && count > 1 {
                        // one step per paragraph; the first uses the chosen trigger, the rest use "each"
                        for i in 0..<count { var pa = a; if i > 0 { pa.on = a.each; pa.delay = 0 }; ctx.anims.append(AnimTarget(spid: id, spec: pa, kind: hasVisual(n) ? "sp" : "spText", para: i)) }
                    } else { ctx.anims.append(AnimTarget(spid: id, spec: a, kind: hasVisual(n) ? "sp" : "spText")) }
                }
                let ln = n.stroke.map { "<a:ln w=\"\(Int(n.strokeWidth * emu))\"><a:solidFill>\(colorXML($0, opacity: n.opacity))</a:solidFill></a:ln>" } ?? "<a:ln><a:noFill/></a:ln>"
                out += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvSpPr\(isTextBox ? " txBox=\"1\"" : "")/><p:nvPr/></p:nvSpPr><p:spPr>\(xfrm(n.frame))\(geometry(n))\(fillXML(n.fill, opacity: n.opacity))\(ln)\(n.shadow ? shadowXML() : "")</p:spPr>\(textBody(n))</p:sp>"
            }
        default: break
        }
        n.children.forEach { emit($0, &out, &ctx, slide: slide) }
    }

    private func shadowXML() -> String {
        let k = deck.scale
        return "<a:effectLst><a:outerShdw blurRad=\"\(Int(40 * k * emu))\" dist=\"\(Int(12 * k * emu))\" dir=\"5400000\" algn=\"t\" rotWithShape=\"0\"><a:srgbClr val=\"000000\"><a:alpha val=\"32000\"/></a:srgbClr></a:outerShdw></a:effectLst>"
    }

    private func textBody(_ n: Node) -> String {
        let anchor: String
        switch n.text?.valign ?? "top" { case "middle": anchor = "ctr"; case "bottom": anchor = "b"; default: anchor = "t" }
        var ins = n.textInset
        if n.type != "text" && n.shape == "roundrect" && n.text != nil {
            // OOXML already insets the text rectangle of a rounded rectangle by ~0.29 of its corner radius
            let g = min(n.radius, min(n.frame.w, n.frame.h) / 2) * 0.29289
            ins = Insets(t: max(0, ins.t - g), r: max(0, ins.r - g), b: max(0, ins.b - g), l: max(0, ins.l - g))
        }
        var body = "<p:txBody><a:bodyPr wrap=\"square\" lIns=\"\(e(ins.l))\" tIns=\"\(e(ins.t))\" rIns=\"\(e(ins.r))\" bIns=\"\(e(ins.b))\" anchor=\"\(anchor)\" rtlCol=\"0\"><a:noAutofit/></a:bodyPr><a:lstStyle/>"
        guard let t = n.text else { return body + "<a:p><a:endParaRPr lang=\"en-US\"/></a:p></p:txBody>" }
        let algn = t.align == "center" ? "ctr" : (t.align == "right" ? "r" : "l")
        for para in t.paragraphs {
            body += "<a:p><a:pPr algn=\"\(algn)\"><a:lnSpc><a:spcPct val=\"\(Int(t.lineHeight * 100_000))\"/></a:lnSpc><a:spcBef><a:spcPts val=\"0\"/></a:spcBef><a:spcAft><a:spcPts val=\"0\"/></a:spcAft></a:pPr>"
            for r in para {
                let sz = Int(((r.size ?? t.size) * 100).rounded())
                let c = r.color ?? t.color
                let spc = Int((t.tracking * 100).rounded())
                body += "<a:r><a:rPr lang=\"en-US\" sz=\"\(sz)\" b=\"\((r.bold ?? t.bold) ? 1 : 0)\" i=\"\((r.italic ?? t.italic) ? 1 : 0)\"\(spc != 0 ? " spc=\"\(spc)\"" : "") dirty=\"0\"><a:solidFill>\(colorXML(c, opacity: 1))</a:solidFill><a:latin typeface=\"\(esc(t.font))\"/><a:cs typeface=\"\(esc(t.font))\"/></a:rPr><a:t>\(esc(r.text))</a:t></a:r>"
            }
            body += "</a:p>"
        }
        return body + "</p:txBody>"
    }

    // MARK: static parts
    static let master = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle><a:lvl1pPr><a:defRPr sz="4400"/></a:lvl1pPr></p:titleStyle><p:bodyStyle><a:lvl1pPr><a:defRPr sz="2800"/></a:lvl1pPr></p:bodyStyle><p:otherStyle><a:lvl1pPr><a:defRPr sz="1800"/></a:lvl1pPr></p:otherStyle></p:txStyles></p:sldMaster>
    """
    static let layout = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank" preserve="1"><p:cSld name="Blank"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>
    """
    static func theme(_ t: Theme) -> String {
        func c(_ k: String, _ d: String) -> String { t.colors[k]?.hex ?? d }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Deck"><a:themeElements><a:clrScheme name="Deck"><a:dk1><a:srgbClr val="\(c("text", "000000"))"/></a:dk1><a:lt1><a:srgbClr val="\(c("bg", "FFFFFF"))"/></a:lt1><a:dk2><a:srgbClr val="\(c("muted", "44546A"))"/></a:dk2><a:lt2><a:srgbClr val="\(c("surface", "E7E6E6"))"/></a:lt2><a:accent1><a:srgbClr val="\(c("accent", "4472C4"))"/></a:accent1><a:accent2><a:srgbClr val="\(c("accent2", "ED7D31"))"/></a:accent2><a:accent3><a:srgbClr val="\(c("accent3", "A5A5A5"))"/></a:accent3><a:accent4><a:srgbClr val="FFC000"/></a:accent4><a:accent5><a:srgbClr val="5B9BD5"/></a:accent5><a:accent6><a:srgbClr val="70AD47"/></a:accent6><a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink></a:clrScheme><a:fontScheme name="Deck"><a:majorFont><a:latin typeface="\(t.headingFont)"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="\(t.bodyFont)"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme><a:fmtScheme name="Deck"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>
        """
    }
}
