import Foundation

/// spec JSON -> layout -> lint -> .pptx (native) -> ONE Keynote call (import, notes, save .key, previews).
enum DeckBuilder {
    struct Options {
        var outputPath: String?
        var strict = false          // fail (before touching Keynote) if lint finds errors
        var keepOpen = true         // leave the finished .key open in Keynote
        var previewDir: String?     // export slide PNGs here
        var dryRun = false          // layout + lint only, never contact Keynote
        var keepPPTX = false
    }

    static func jsonObject(from value: Any) throws -> [String: Any] {
        if let d = value as? [String: Any] { return d }
        if let s = value as? String, let data = s.data(using: .utf8), let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return d }
        throw KeynoteMCPError("The deck spec must be a JSON object with a \"slides\" array.")
    }

    static func build(spec raw: [String: Any], options: Options) throws -> String {
        let t0 = Date()
        func ms(_ since: Date) -> Int { Int(Date().timeIntervalSince(since) * 1000) }
        var timings: [String: Int] = [:]

        let deck = try DeckParser.parse(raw)
        // normalise image paths once
        func fixPaths(_ n: Node) { if let p = n.imagePath { n.imagePath = Paths.normalize(p) }; if let v = n.videoPath { n.videoPath = Paths.normalize(v) }; n.children.forEach(fixPaths) }
        deck.slides.forEach { fixPaths($0.root) }

        let t1 = Date()
        LayoutEngine(deck: deck).run()
        timings["layout"] = ms(t1)
        let issues = DeckLinter(deck: deck).run()
        let errors = issues.filter { $0.level == "error" }
        if options.strict && !errors.isEmpty {
            throw KeynoteMCPError("Layout has \(errors.count) error(s); nothing was built (strict mode):\n" + errors.map { "slide \($0.slide) [\($0.element)]: \($0.message)" }.joined(separator: "\n"))
        }

        var result: [String: Any] = ["slides": deck.slides.count, "canvas": "\(Int(deck.canvasW))x\(Int(deck.canvasH))",
                                     "issues": issues.map { ["level": $0.level, "slide": $0.slide, "element": $0.element, "message": $0.message] }]
        if options.dryRun {
            timings["total"] = ms(t0); result["timings_ms"] = timings; result["dry_run"] = true
            return pretty(result)
        }
        guard let outRaw = options.outputPath ?? (raw["output_path"] as? String) else { throw KeynoteMCPError("output_path is required (where to save the .key).") }
        let out = try Paths.output(outRaw, ext: "key")

        // render images in parallel
        let t2 = Date()
        var jobs: [Node] = []
        func collect(_ n: Node) { if n.type == "image", n.imagePath != nil { jobs.append(n) }; n.children.forEach(collect) }
        deck.slides.forEach { collect($0.root) }
        final class Box: @unchecked Sendable { var images: [String: Imaging.Output] = [:]; var error: Error?; let lock = NSLock() }
        let box = Box()
        let work = jobs.map { n in (key: n.path, path: n.imagePath!, w: n.frame.w, h: n.frame.h, fit: n.fit, focus: n.focus, radius: n.radius) }
        DispatchQueue.concurrentPerform(iterations: work.count) { i in
            let j = work[i]
            do {
                let o = try Imaging.render(path: j.path, frameW: j.w, frameH: j.h, fit: j.fit, focus: j.focus, radius: j.radius)
                box.lock.lock(); box.images[j.key] = o; box.lock.unlock()
            } catch { box.lock.lock(); box.error = error; box.lock.unlock() }
        }
        if let e = box.error { throw e }
        timings["images"] = ms(t2)

        let t3 = Date()
        let pptx = try PPTXWriter(deck: deck).build(images: box.images)
        let tmpName = "kmcp-" + UUID().uuidString.prefix(8).lowercased()
        let tmpDir = FileManager.default.temporaryDirectory
        let pptxURL = tmpDir.appendingPathComponent(tmpName + ".pptx")
        try pptx.write(to: pptxURL)
        timings["pptx"] = ms(t3)

        // videos are pasted in after the import; collect them with their final frames
        var videos: [(slide: Int, node: Node)] = []
        func collectVideos(_ n: Node, _ slide: Int) { if n.videoPath != nil { videos.append((slide, n)) }; n.children.forEach { collectVideos($0, slide) } }
        deck.slides.forEach { collectVideos($0.root, $0.index) }

        // Keynote: one script
        var previews = ""
        if let pd = options.previewDir {
            let dir = try Paths.output(pd + "/x").replacingOccurrences(of: "/x", with: "")
            try? FileManager.default.removeItem(atPath: dir)
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            previews = "export d to POSIX file \(AS.str(dir)) as slide images with properties {image format:PNG}"
            result["preview_dir"] = dir
        }
        let notesLines = deck.slides.compactMap { s in s.notes.map { "set presenter notes of slide \(s.index) of d to \(AS.str($0))" } }.joined(separator: "\n")
        // remove an older copy of the same deck (open or on disk) so we never leave two decks open or hit a replace prompt
        try? FileManager.default.removeItem(atPath: out)
        let finishLines = """
            \(previews)
            set n to (count of slides of d) as text
            \(options.keepOpen ? "" : "close d saving no")
            return n
        """
        // Anything that goes wrong after Keynote has the import open closes that temporary document, so a failure never leaves an unsaved deck behind.
        let script = """
        tell \(KeynoteApp.ref)
            my kn_sweep()
            set old to my kn_find(\(AS.str(out)))
            if old is not missing value then close old saving no
            open (POSIX file \(AS.str(pptxURL.path)))
            set d to missing value
            repeat 120 times
                repeat with i from 1 to (count of documents)
                    if (name of document i) contains \(AS.str(tmpName)) then set d to document i
                end repeat
                if d is not missing value then exit repeat
                delay 0.1
            end repeat
            if d is missing value then error "Keynote did not import the generated deck. If Keynote is showing a dialog (for example about missing fonts), dismiss it and try again."
            try
                \(notesLines)
                save d in POSIX file \(AS.str(out))
                -- some Keynote versions invalidate the reference on save: look the document up again by its path
                set d to my kn_find(\(AS.str(out)))
                if d is missing value then set d to my kn_front()
                \(videos.isEmpty ? finishLines : "return (count of slides of d) as text")
            on error em number en
                try
                    close d saving no
                end try
                error em number en
            end try
        end tell
        """
        let t4 = Date()
        var slideCount = ""
        do { slideCount = try AppleScriptRunner.run(script, timeout: 120) }
        catch { sweepQuietly(); try? FileManager.default.removeItem(at: pptxURL); throw error }
        if !videos.isEmpty {
            var videoNotes: [String] = []
            for v in videos {
                do {
                    _ = try KeynoteBridge.addVideo(documentPath: out, slideIndex: v.slide, videoPath: v.node.videoPath!, x: v.node.frame.x, y: v.node.frame.y, width: v.node.frame.w, height: v.node.frame.h, autoplay: false, loop: v.node.loop, volume: v.node.volume)
                } catch { videoNotes.append("slide \(v.slide): \(error)") }
            }
            let finish = """
            tell \(KeynoteApp.ref)
                set d to my kn_find(\(AS.str(out)))
                if d is missing value then set d to my kn_front()
                \(finishLines)
            end tell
            """
            do { slideCount = try AppleScriptRunner.run(finish, timeout: 120) } catch { sweepQuietly(); throw error }
            result["videos_added"] = videos.count - videoNotes.count
            if !videoNotes.isEmpty { result["video_errors"] = videoNotes }
        }
        timings["keynote"] = ms(t4)
        if !options.keepPPTX { try? FileManager.default.removeItem(at: pptxURL) } else { result["pptx"] = pptxURL.path }

        // keep the spec beside the deck so it can be edited and rebuilt
        let specPath = (out as NSString).deletingPathExtension + ".deck.json"
        if let data = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: URL(fileURLWithPath: specPath)) }

        result["output"] = out; result["spec_saved_to"] = specPath; result["keynote_slides"] = Int(slideCount) ?? slideCount
        timings["total"] = ms(t0); result["timings_ms"] = timings
        return pretty(result)
    }

    /// Close any leftover import documents (named kmcp-…) after a failure; never touches the user's own documents.
    static func sweepQuietly() { _ = try? AppleScriptRunner.run("tell \(KeynoteApp.ref) to my kn_sweep()", timeout: 8) }

    static func pretty(_ o: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]), let s = String(data: d, encoding: .utf8) else { return "\(o)" }
        return s
    }
}
