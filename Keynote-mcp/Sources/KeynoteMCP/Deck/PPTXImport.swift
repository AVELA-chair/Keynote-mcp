import Foundation

/// Checks a presentation file before Keynote sees it, and removes what Keynote refuses (speaker-note parts), keeping the notes text.
enum PPTXImport {
    struct Prepared {
        var path: String
        var notes: [Int: String] = [:]   // 1-based slide index -> speaker notes
        var strippedNotes = false
        var dir: URL? = nil
    }

    static let keynoteOpens: Set<String> = ["pptx", "ppt", "pps", "ppsx", "potx", "pot", "key", "kth", "odp"]

    @discardableResult
    private static func tool(_ exe: String, _ args: [String], cwd: URL? = nil) -> (Int32, String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    private static func xmlUnescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }
    private static func matches(_ pattern: String, in s: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i in m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
        }
    }

    static func prepare(input: String, workDir: URL, baseName: String) throws -> Prepared {
        let ext = (input as NSString).pathExtension.lowercased()
        let attrs = try? FileManager.default.attributesOfItem(atPath: input)
        if (attrs?[.size] as? Int) == 0 { throw KeynoteMCPError("'\((input as NSString).lastPathComponent)' is empty (0 bytes). Re-export or re-download it.") }
        guard keynoteOpens.contains(ext) else {
            throw KeynoteMCPError("Keynote cannot import .\(ext.isEmpty ? "(no extension)" : ext) files. Supported: \(keynoteOpens.sorted().joined(separator: ", ")). For a PDF, use make_image_slides. For Google Slides, download it as .pptx first.")
        }
        let copy = workDir.appendingPathComponent("\(baseName).\(ext)")
        guard ext == "pptx" || ext == "potx" else {
            try FileManager.default.copyItem(atPath: input, toPath: copy.path)
            return Prepared(path: copy.path)
        }
        // pptx is a zip: check it really is one and really is PowerPoint
        let (zst, zout) = tool("/usr/bin/unzip", ["-tq", input])
        if zst != 0 {
            var head = ""; if let h = FileHandle(forReadingAtPath: input) { head = String(decoding: h.readData(ofLength: 12), as: UTF8.self).filter { $0.isASCII && !$0.isNewline }; try? h.close() }
            let hint = head.lowercased().hasPrefix("<!doctype") || head.lowercased().hasPrefix("<html") ? " It is an HTML page (probably a failed or login-gated download), not a PowerPoint file." : head.hasPrefix("%PDF") ? " It is actually a PDF." : " The file is damaged or is not really a .pptx."
            _ = zout; throw KeynoteMCPError("Not a valid .pptx: it cannot be opened as a zip archive.\(hint)")
        }
        let dir = workDir.appendingPathComponent(baseName + "-x")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (ust, uout) = tool("/usr/bin/unzip", ["-q", "-o", input, "-d", dir.path])
        if ust != 0 { throw KeynoteMCPError("Could not unpack the .pptx: \(uout.prefix(300))") }
        let presURL = dir.appendingPathComponent("ppt/presentation.xml")
        guard let pres = read(presURL) else {
            throw KeynoteMCPError("This is a zip file but not a PowerPoint presentation: ppt/presentation.xml is missing. It may be a .docx or .xlsx renamed to .pptx.")
        }
        let hasNotes = FileManager.default.fileExists(atPath: dir.appendingPathComponent("ppt/notesSlides").path) || FileManager.default.fileExists(atPath: dir.appendingPathComponent("ppt/notesMasters").path)
        var out = Prepared(path: copy.path, dir: dir)
        if !hasNotes { try FileManager.default.copyItem(atPath: input, toPath: copy.path); return out }

        // Read the notes text, slide by slide, in presentation order
        let presRels = read(dir.appendingPathComponent("ppt/_rels/presentation.xml.rels")) ?? ""
        var target: [String: String] = [:]
        for m in matches("<Relationship\\s[^>]*>", in: presRels) {
            let tag = m[0]
            if let id = matches("Id=\"([^\"]+)\"", in: tag).first?[1], let t = matches("Target=\"([^\"]+)\"", in: tag).first?[1] { target[id] = t }
        }
        let order = matches("<p:sldId\\s[^>]*r:id=\"([^\"]+)\"", in: pres).map { $0[1] }
        for (i, rid) in order.enumerated() {
            guard let t = target[rid] else { continue }
            let slideFile = (t as NSString).lastPathComponent
            guard let rels = read(dir.appendingPathComponent("ppt/slides/_rels/\(slideFile).rels")) else { continue }
            var notesFile: String? = nil
            for m in matches("<Relationship\\s[^>]*>", in: rels) where m[0].contains("/notesSlide\"") {
                notesFile = matches("Target=\"([^\"]+)\"", in: m[0]).first.map { ($0[1] as NSString).lastPathComponent }
            }
            guard let nf = notesFile, let nx = read(dir.appendingPathComponent("ppt/notesSlides/\(nf)")) else { continue }
            var paras: [String] = []
            for sp in matches("<p:sp>.*?</p:sp>", in: nx) where sp[0].contains("type=\"body\"") {
                for p in matches("<a:p>.*?</a:p>|<a:p\\s[^>]*>.*?</a:p>", in: sp[0]) {
                    paras.append(xmlUnescape(matches("<a:t[^>]*>(.*?)</a:t>", in: p[0]).map { $0[1] }.joined()))
                }
            }
            let text = paras.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.notes[i + 1] = text }
        }

        // Remove the notes parts Keynote refuses
        let fm = FileManager.default
        try? fm.removeItem(at: dir.appendingPathComponent("ppt/notesSlides"))
        try? fm.removeItem(at: dir.appendingPathComponent("ppt/notesMasters"))
        func rewrite(_ rel: String, _ f: (String) -> String) { let u = dir.appendingPathComponent(rel); if let s = read(u) { try? f(s).write(to: u, atomically: true, encoding: .utf8) } }
        rewrite("[Content_Types].xml") { $0.replacingOccurrences(of: "<Override [^>]*notes(Slide|Master)[^>]*/>", with: "", options: .regularExpression) }
        rewrite("ppt/_rels/presentation.xml.rels") { $0.replacingOccurrences(of: "<Relationship [^>]*notes(Slide|Master)[^>]*/>", with: "", options: .regularExpression) }
        rewrite("ppt/presentation.xml") { $0.replacingOccurrences(of: "<p:notesMasterIdLst>.*?</p:notesMasterIdLst>", with: "", options: [.regularExpression]) }
        if let files = try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("ppt/slides/_rels").path) {
            for f in files { rewrite("ppt/slides/_rels/\(f)") { $0.replacingOccurrences(of: "<Relationship [^>]*notesSlide[^>]*/>", with: "", options: .regularExpression) } }
        }
        try? fm.removeItem(at: copy)
        let top = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let (zs, zo) = tool("/usr/bin/zip", ["-q", "-X", "-r", copy.path] + top, cwd: dir)
        if zs != 0 { throw KeynoteMCPError("Could not repack the .pptx after removing speaker notes: \(zo.prefix(200))") }
        out.strippedNotes = true
        return out
    }
}
