import Foundation
import AppKit

// MARK: - AppleScript Error

enum AppleScriptError: Error, LocalizedError {
    case executionFailed(String)
    case noResult

    var errorDescription: String? {
        switch self {
        case .executionFailed(let msg):
            // Messages we raised ourselves (error "...") arrive as "<file>:n:n: execution error: TEXT (-2700)"; show just TEXT
            if msg.contains("execution error: "), msg.hasSuffix("(-2700)"), let r = msg.range(of: "execution error: ") {
                return String(msg[r.upperBound...].dropLast(7)).trimmingCharacters(in: .whitespaces)
            }
            return "AppleScript error: \(msg)"
        case .noResult: return "AppleScript returned no result"
        }
    }
}

// MARK: - AppleScript Runner

struct AppleScriptRunner {
    /// One script at a time: Keynote (and its UI) can't safely interleave requests.
    private static let lock = NSLock()

    /// Runs an AppleScript with a hard timeout, returning the string result.
    /// The shared handlers (kn_open, kn_find, kn_front) are prepended to every script.
    @discardableResult
    static func run(_ script: String, timeout: TimeInterval = 30) throws -> String {
        lock.lock(); defer { lock.unlock() }
        guard KeynoteApp.installed else {
            throw KeynoteMCPError("Keynote (\(KeynoteApp.bundleID)) is not installed. Set KEYNOTE_MCP_APP=free|creator|<bundle id> to choose another.")
        }
        let full = Prelude.source + "\n\n" + script + "\n"

        // Run through /usr/bin/osascript: a separate process we can kill on timeout,
        // and one macOS already trusts to send Apple events (an in-process NSAppleScript can hang forever).
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("keynote-mcp-\(UUID().uuidString).applescript")
        try full.write(to: tmp, atomically: true, encoding: .utf8)
        if ProcessInfo.processInfo.environment["KEYNOTE_MCP_DEBUG"] != nil { try? full.write(toFile: "/tmp/keynote-mcp-last.applescript", atomically: true, encoding: .utf8) }
        defer { try? FileManager.default.removeItem(at: tmp) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = [tmp.path]
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        try proc.run()

        // Drain pipes on background threads so a chatty script can't fill the buffer and stall.
        final class Box: @unchecked Sendable { var out = Data(); var err = Data() }
        let box = Box()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { box.out = outPipe.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { box.err = errPipe.fileHandleForReading.readDataToEndOfFile(); g.leave() }

        if done.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            _ = done.wait(timeout: .now() + 3)
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            throw AppleScriptError.executionFailed(
                "Keynote did not respond within \(Int(timeout))s. It may be showing a dialog (missing fonts, a password, a save prompt) or waiting for a macOS permission. Dismiss it and retry."
            )
        }
        g.wait()
        let stdout = String(data: box.out, encoding: .utf8) ?? ""
        let stderr = String(data: box.err, encoding: .utf8) ?? ""
        if proc.terminationStatus != 0 {
            throw AppleScriptError.executionFailed(friendly(stderr))
        }
        return stdout.hasSuffix("\n") ? String(stdout.dropLast()) : stdout
    }

    /// Turn the common raw AppleScript errors into something actionable.
    private static func friendly(_ stderr: String) -> String {
        let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        func has(_ n: Int) -> Bool { msg.contains("(\(n))") }
        if has(-1743) || has(-1744) {
            return "macOS blocked control of Keynote. Open System Settings > Privacy & Security > Automation and allow your terminal (or Claude) to control Keynote. (\(msg))"
        }
        if has(-600) || has(-10810) { return "Keynote is not running and could not be launched. (\(msg))" }
        if has(-1728) || has(-1719) { return "Keynote could not find that slide, object or document. Check the slide and object numbers. (\(msg))" }
        if has(-128) { return "The action was cancelled in Keynote." }
        if has(-1712) { return "Keynote took too long to answer an Apple event. (\(msg))" }
        return msg.isEmpty ? "Unknown AppleScript error" : msg
    }
}

// MARK: - Keynote Bridge

enum KeynoteBridge {

    // -------------------------------------------------------------------------
    // MARK: Create & Edit
    // -------------------------------------------------------------------------

    /// Create a new Keynote presentation with an optional theme.
    /// Returns the file path of the new document.
    static func createPresentation(title: String, theme: String?, outputPath: String) throws -> String {
        let outputPath = try Paths.output(outputPath, ext: "key")
        let themeLine: String
        if let theme = theme, !theme.isEmpty {
            themeLine = "set the document theme of newDoc to theme \(AS.str(theme))"
        } else {
            themeLine = ""
        }
        // if anything fails after the document exists, close it so no unsaved "Untitled" deck is left behind
        let script = """
        tell \(KeynoteApp.ref)
            set newDoc to make new document with properties {name:\(AS.str(title))}
            try
                \(themeLine)
                save newDoc in POSIX file \(AS.str(outputPath))
                return POSIX path of (file of newDoc as alias)
            on error em number en
                try
                    close newDoc saving no
                end try
                error em number en
            end try
        end tell
        """
        let path = try AppleScriptRunner.run(script)
        return path.isEmpty ? outputPath : path
    }

    /// Add a slide at a given position (1-based). Layout can be "Title & Content", "Blank", etc.
    static func addSlide(documentPath: String, position: Int?, layout: String?) throws -> String {
        let positionLine = position.map { "at slide \($0)" } ?? ""
        let layoutLine = layout.map { "set base layout of newSlide to my kn_layout(kDoc, \(AS.str($0)))" } ?? ""

        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set newSlide to make new slide \(positionLine)
                \(layoutLine)
                set slideIndex to slide number of newSlide
            end tell
            save kDoc
            return slideIndex as text
        end tell
        """
        let index = try AppleScriptRunner.run(script)
        return "Added slide at index \(index)"
    }

    /// Set the title and body text on a specific slide (1-based index).
    static func setSlideContent(documentPath: String, slideIndex: Int, title: String?, body: String?) throws -> String {
        var lines: [String] = []
        if let title = title {
            lines.append("set object text of default title item of slide \(slideIndex) to \(AS.str(title))")
        }
        if let body = body {
            lines.append("set object text of default body item of slide \(slideIndex) to \(AS.str(body))")
        }
        guard !lines.isEmpty else { return "Nothing to set" }

        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                \(lines.joined(separator: "\n                "))
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Slide \(slideIndex) content updated"
    }

    /// Add a text box to a slide with specified text and optional position/size.
    /// Position is set AFTER text to avoid auto-resize offset issues.
    static func addTextBox(
        documentPath: String,
        slideIndex: Int,
        text: String,
        x: Double?, y: Double?,
        width: Double?, height: Double?
    ) throws -> String {
        let safeText = text
        let w = Int(width ?? 400)
        let h = Int(height ?? 100)
        let px = Int(x ?? 100)
        let py = Int(y ?? 100)

        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    -- Create without position first; set text; then position (avoids auto-resize offset)
                    set tb to make new text item at end with properties {width:\(w), height:\(h)}
                    set object text of tb to \(AS.str(safeText))
                    set position of tb to {\(px), \(py)}
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Text box added to slide \(slideIndex) at (\(px), \(py))"
    }

    /// Add an image to a slide. Keynote's scripting interface cannot create images (`make new image`
    /// silently does nothing), so the picture goes through the clipboard and Edit > Paste, then the item
    /// is verified, positioned and sized. The user's clipboard is saved and restored.
    static func addImage(
        documentPath: String,
        slideIndex: Int,
        imagePath: String,
        x: Double?, y: Double?,
        width: Double?, height: Double?,
        radius: Double? = nil,
        fit: String? = nil
    ) throws -> String {
        let img = try Paths.existing(imagePath, what: "Image")
        let doc = try Paths.existing(documentPath, what: "Presentation")
        guard slideIndex >= 1 else { throw KeynoteMCPError("slide_index starts at 1.") }

        // Pre-render when the caller wants an exact frame, crop mode or rounded corners.
        var pngData: Data?
        if let w = width, let h = height, w > 0, h > 0 {
            let out = try Imaging.render(path: img, frameW: w, frameH: h, fit: (fit ?? "cover").lowercased(), focus: (0.5, 0.5), radius: radius ?? 0)
            pngData = out.data
        } else if let r = radius, r > 0 {
            throw KeynoteMCPError("radius needs both width and height.")
        }
        let image: NSImage
        if let d = pngData, let i = NSImage(data: d) { image = i }
        else if let i = NSImage(contentsOfFile: img) { image = i }
        else { throw KeynoteMCPError("Can't read image: \(imagePath)") }

        let geom = [
            x.flatMap { px in y.map { py in "set position of itm to {\(AS.num(px)), \(AS.num(py))}" } },
            width.map { "set width of itm to \(AS.num($0))" },
            height.map { "set height of itm to \(AS.num($0))" }
        ].compactMap { $0 }.joined(separator: "\n")
        try pasteMedia(doc: doc, slideIndex: slideIndex, what: "image", tries: 25, put: { $0.writeObjects([image]) }, afterPaste: geom)
        return "Image added to slide \(slideIndex)"
    }

    /// Put media on the clipboard, paste it into a slide through Edit > Paste (Keynote's `make new image/movie` silently does nothing),
    /// wait until the item count grows, run `afterPaste` (AppleScript that sees `itm` and `kDoc`), save, and restore the user's clipboard.
    static func pasteMedia(doc: String, slideIndex: Int, what: String, tries: Int, put: (NSPasteboard) -> Bool, afterPaste: String) throws {
        guard slideIndex >= 1 else { throw KeynoteMCPError("slide_index starts at 1.") }
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        defer {
            pb.clearContents()
            let items = saved.map { pairs -> NSPasteboardItem in
                let it = NSPasteboardItem(); for (t, d) in pairs { it.setData(d, forType: t) }; return it
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
        pb.clearContents()
        guard put(pb) else { throw KeynoteMCPError("Could not place the \(what) on the clipboard.") }
        let script = """
        tell \(KeynoteApp.ref)
            activate
            set kDoc to my kn_open(\(AS.str(doc)))
            if \(slideIndex) > (count of slides of kDoc) then error "Slide \(slideIndex) does not exist (the deck has " & (count of slides of kDoc) & " slides)."
            set current slide of kDoc to slide \(slideIndex) of kDoc
            set n0 to count of iWork items of slide \(slideIndex) of kDoc
        end tell
        set ok to false
        repeat 3 times
            tell application "System Events"
                tell (first process whose bundle identifier is "\(KeynoteApp.bundleID)")
                    set frontmost to true
                    click menu item "Paste" of menu "Edit" of menu bar 1
                end tell
            end tell
            repeat \(tries) times
                delay 0.12
                tell \(KeynoteApp.ref) to set n1 to count of iWork items of slide \(slideIndex) of kDoc
                if n1 > n0 then
                    set ok to true
                    exit repeat
                end if
            end repeat
            if ok then exit repeat
        end repeat
        if not ok then error "Keynote did not paste the \(what). Keep Keynote in front, and make sure your terminal has Accessibility permission (System Settings > Privacy & Security > Accessibility)."
        tell \(KeynoteApp.ref)
            set itm to iWork item n1 of slide \(slideIndex) of kDoc
            \(afterPaste)
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script, timeout: 40 + Double(tries) * 0.2)
    }

    /// Add a video (MOV, MP4) to a slide with optional position, size, and playback settings.
    /// Add a video. `make new movie` silently does nothing in Keynote, so the file goes through the clipboard like images do.
    /// Keynote exposes no autoplay property, so `autoplay` cannot be honoured; the movie starts on click or via a build.
    static func addVideo(
        documentPath: String,
        slideIndex: Int,
        videoPath: String,
        x: Double?, y: Double?,
        width: Double?, height: Double?,
        autoplay: Bool,
        loop: Bool,
        volume: Int? = nil
    ) throws -> String {
        let video = try Paths.existing(videoPath, what: "Video")
        let doc = try Paths.existing(documentPath, what: "Presentation")
        let ext = (video as NSString).pathExtension.lowercased()
        guard ["mov", "mp4", "m4v"].contains(ext) else {
            throw KeynoteMCPError("Keynote plays .mov, .mp4 and .m4v video. '\(ext.isEmpty ? "(no extension)" : "." + ext)' is not one of those; convert it first (for example with: ffmpeg -i in.\(ext) out.mp4). For animated GIFs use build_deck, which keeps them animated.")
        }
        let slide = slideIndex
        var geom: [String] = []
        if let x, let y { geom.append("set position of itm to {\(AS.num(x)), \(AS.num(y))}") }
        if let width { geom.append("set width of itm to \(AS.num(width))") }
        if let height { geom.append("set height of itm to \(AS.num(height))") }
        geom.append("set mv to movie (count of movies of slide \(slide) of kDoc) of slide \(slide) of kDoc")
        geom.append("try\n set repetition method of mv to \(loop ? "loop" : "none")\n end try")
        if let volume { geom.append("try\n set movie volume of mv to \(max(0, min(100, volume)))\n end try") }
        let url = URL(fileURLWithPath: video)
        try pasteMedia(doc: doc, slideIndex: slide, what: "video", tries: 120, put: { $0.writeObjects([url as NSURL]) }, afterPaste: geom.joined(separator: "\n"))
        try verifyMovieSaved(doc: doc, ext: ext)
        var msg = "Video added to slide \(slide) (loop: \(loop)\(volume.map { ", volume: \($0)" } ?? ""))."
        if autoplay { msg += " Keynote's scripting has no autoplay setting, so it starts on click; set Start Movie > Automatically in Keynote's Movie inspector if you need that." }
        return msg
    }

    /// Fail loudly unless the saved .key really contains a movie file under Data/.
    static func verifyMovieSaved(doc: String, ext: String) throws {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: doc, isDirectory: &isDir)
        let p = Process(); let pipe = Pipe()
        if isDir.boolValue { p.executableURL = URL(fileURLWithPath: "/usr/bin/find"); p.arguments = [doc + "/Data", "-iname", "*.mp4", "-o", "-iname", "*.mov", "-o", "-iname", "*.m4v"] }
        else { p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); p.arguments = ["-Z1", doc] }
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.lowercased() ?? ""
        let found = out.split(separator: "\n").contains { l in l.contains("data/") && [".mp4", ".mov", ".m4v"].contains(where: l.hasSuffix) } || (isDir.boolValue && !out.isEmpty)
        if !found { throw KeynoteMCPError("The video was pasted but the saved file has no movie under Data/, so it would be lost. Try again with Keynote in front.") }
    }

    /// Set the theme of an existing presentation.
    static func setTheme(documentPath: String, themeName: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            set document theme of kDoc to theme \(AS.str(themeName))
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Theme set to \(AS.str(themeName))"
    }

    // -------------------------------------------------------------------------
    // MARK: Read
    // -------------------------------------------------------------------------

    /// Get high-level info about a presentation: slide count, theme, name.
    static func getPresentationInfo(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set docName to name
                set slideCount to count of slides
                set themeName to name of document theme
                return "name:" & docName & "|slides:" & slideCount & "|theme:" & themeName
            end tell
        end tell
        """
        let raw = try AppleScriptRunner.run(script)
        // Parse the pipe-separated result into readable JSON-ish text
        let parts = raw.split(separator: "|").map(String.init)
        return parts.joined(separator: "\n")
    }

    /// List all slides with their index and title.
    static func listSlides(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set output to ""
                repeat with i from 1 to count of slides
                    set s to slide i
                    set slideTitle to ""
                    try
                        set slideTitle to object text of default title item of s
                    end try
                    set output to output & i & ":" & slideTitle & "|"
                end repeat
                return output
            end tell
        end tell
        """
        let raw = try AppleScriptRunner.run(script)
        let slides = raw.split(separator: "|").map(String.init).filter { !$0.isEmpty }
        return slides.map { "Slide \($0)" }.joined(separator: "\n")
    }

    /// Get detailed content of a specific slide.
    static func getSlideContent(documentPath: String, slideIndex: Int) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    set titleText to ""
                    set bodyText to ""
                    set notes to presenter notes
                    try
                        set titleText to object text of default title item
                    end try
                    try
                        set bodyText to object text of default body item
                    end try
                    return "title:" & titleText & "|body:" & bodyText & "|notes:" & notes
                end tell
            end tell
        end tell
        """
        let raw = try AppleScriptRunner.run(script)
        let parts = raw.split(separator: "|").map(String.init)
        return parts.joined(separator: "\n")
    }

    // -------------------------------------------------------------------------
    // MARK: Run & Export
    // -------------------------------------------------------------------------

    /// Open a Keynote file (brings it to front).
    static func openPresentation(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            activate
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Opened \(documentPath)"
    }

    /// Start the slideshow for the front document.
    static func startSlideshow(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            start the kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Slideshow started"
    }

    /// Stop the running slideshow (of the given document, or the front one).
    static func stopSlideshow(documentPath: String? = nil) throws -> String {
        let docExpr = try documentPath.map { "my kn_open(\(AS.str(try Paths.existing($0, what: "Presentation"))))" } ?? "my kn_front()"
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to \(docExpr)
            stop kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Slideshow stopped"
    }

    /// Export a presentation to PDF, PowerPoint, or images.
    /// format: "PDF", "Microsoft PowerPoint", "HTML", "QuickTime Movie"
    static func exportPresentation(
        documentPath: String,
        exportPath: String,
        format: String
    ) throws -> String {
        let fmt = try AS.token(format, what: "export format", allowed: ["PDF", "Microsoft PowerPoint", "HTML", "QuickTime movie", "slide images", "Keynote 09"])
        let out = try Paths.output(exportPath)
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            export kDoc to POSIX file \(AS.str(out)) as \(fmt)
        end tell
        """
        try AppleScriptRunner.run(script, timeout: 120)
        return "Exported to \(exportPath) as \(format)"
    }

    // -------------------------------------------------------------------------
    // MARK: Bulk Read (performance)
    // -------------------------------------------------------------------------

    /// Get ALL slides in a single AppleScript round-trip.
    /// Use this instead of calling get_slide_content N times — far faster.
    static func getAllSlides(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set slideCount to count of slides
                set output to "slide_count:" & slideCount & "\n"
                repeat with i from 1 to slideCount
                    set s to slide i
                    set titleText to ""
                    set bodyText to ""
                    set slideNotes to ""
                    try
                        set titleText to object text of default title item of s
                    end try
                    try
                        set bodyText to object text of default body item of s
                    end try
                    try
                        set slideNotes to presenter notes of s
                    end try
                    set output to output & "---SLIDE:" & i & "\n"
                    set output to output & "title:" & titleText & "\n"
                    set output to output & "body:" & bodyText & "\n"
                    set output to output & "notes:" & slideNotes & "\n"
                end repeat
                return output
            end tell
        end tell
        """
        return try AppleScriptRunner.run(script)
    }

    // -------------------------------------------------------------------------
    // MARK: Explicit Save
    // -------------------------------------------------------------------------

    // -------------------------------------------------------------------------
    // MARK: New Tools
    // -------------------------------------------------------------------------

    /// List all installed Keynote themes by name.
    static func listThemes() throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set output to ""
            repeat with t in themes
                set output to output & name of t & "\n"
            end repeat
            return output
        end tell
        """
        let raw = try AppleScriptRunner.run(script)
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Delete a slide at the given 1-based index.
    static func deleteSlide(documentPath: String, slideIndex: Int) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                delete slide \(slideIndex)
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Slide \(slideIndex) deleted"
    }

    /// Duplicate a slide at the given 1-based index.
    static func duplicateSlide(documentPath: String, slideIndex: Int) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                if \(slideIndex) > (count of slides) or \(slideIndex) < 1 then error "Slide \(slideIndex) does not exist."
                duplicate slide \(slideIndex) to after slide \(slideIndex)
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Slide \(slideIndex) duplicated as slide \(slideIndex + 1)"
    }

    /// Set the presenter notes on a specific slide.
    static func setPresenterNotes(documentPath: String, slideIndex: Int, notes: String) throws -> String {
        let escaped = notes
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set presenter notes of slide \(slideIndex) to \(AS.str(escaped))
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Presenter notes set on slide \(slideIndex)"
    }

    /// Set the slide transition. Effect names: magic move, dissolve, push, wipe, reveal, cube,
    /// flip, shimmer, sparkle, swing, fall, confetti, mosaic, page flip, pivot, etc.
    static func setSlideTransition(
        documentPath: String,
        slideIndex: Int,
        effect: String,
        duration: Double?,
        direction: String?
    ) throws -> String {
        var props = "transition effect:\(effect)"
        if let d = duration { props += ", transition duration:\(d)" }
        if let dir = direction { props += ", transition direction:\(dir)" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set transition properties of slide \(slideIndex) to {\(props)}
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Transition '\(effect)' set on slide \(slideIndex)"
    }

    /// Set document-level properties: slide_numbers_showing, auto_loop, auto_play,
    /// auto_restart, max_idle_duration, width, height.
    static func setDocumentProperties(
        documentPath: String,
        slideNumbersShowing: Bool?,
        autoLoop: Bool?,
        autoPlay: Bool?,
        autoRestart: Bool?,
        maxIdleDuration: Int?,
        width: Int?,
        height: Int?
    ) throws -> String {
        var lines: [String] = []
        if let v = slideNumbersShowing { lines.append("set slide numbers showing to \(v)") }
        if let v = autoLoop           { lines.append("set auto loop to \(v)") }
        if let v = autoPlay           { lines.append("set auto play to \(v)") }
        if let v = autoRestart        { lines.append("set auto restart to \(v)") }
        if let v = maxIdleDuration    { lines.append("set maximum idle duration to \(v)") }
        if let v = width              { lines.append("set width to \(v)") }
        if let v = height             { lines.append("set height to \(v)") }
        guard !lines.isEmpty else { return "Nothing to set" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                \(lines.joined(separator: "\n                "))
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Document properties updated: \(lines.joined(separator: ", "))"
    }

    /// Mark or unmark a slide as skipped.
    static func skipSlide(documentPath: String, slideIndex: Int, skip: Bool) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set skipped of slide \(slideIndex) to \(skip)
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Slide \(slideIndex) \(skip ? "marked as skipped" : "unskipped")"
    }

    /// Advance to the next slide during a running slideshow.
    static func showNextSlide(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc to show next
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Advanced to next slide"
    }

    /// Go back to the previous slide during a running slideshow.
    static func showPreviousSlide(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc to show previous
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Went back to previous slide"
    }

    /// Bulk-create slides from a list of image file paths.
    static func makeImageSlides(documentPath: String, imagePaths: [String]) throws -> String {
        let fileList = imagePaths.map { "POSIX file \(AS.str(Paths.normalize($0)))" }.joined(separator: ", ")
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            make image slides from kDoc image files {\(fileList)}
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Created \(imagePaths.count) image slide(s)"
    }

    /// Move and/or resize the Nth object on a slide (1-based object index).
    static func setObjectPosition(
        documentPath: String,
        slideIndex: Int,
        objectIndex: Int,
        x: Double?, y: Double?,
        width: Double?, height: Double?,
        rotation: Double?
    ) throws -> String {
        var lines: [String] = []
        if let x = x, let y = y { lines.append("set position of item \(objectIndex) to {\(Int(x)), \(Int(y))}") }
        if let w = width         { lines.append("set width of item \(objectIndex) to \(Int(w))") }
        if let h = height        { lines.append("set height of item \(objectIndex) to \(Int(h))") }
        if let r = rotation      { lines.append("set rotation of item \(objectIndex) to \(r)") }
        guard !lines.isEmpty else { return "Nothing to change" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    \(lines.joined(separator: "\n                    "))
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Object \(objectIndex) on slide \(slideIndex) updated"
    }

    // -------------------------------------------------------------------------
    // MARK: Text & Object Styling
    // -------------------------------------------------------------------------

    /// Set font name, size, and/or color on a specific shape's text.
    /// Color values are 0–255 RGB.
    static func setTextStyle(
        documentPath: String,
        slideIndex: Int,
        objectIndex: Int,
        fontName: String?,
        fontSize: Double?,
        colorR: Int?, colorG: Int?, colorB: Int?
    ) throws -> String {
        var lines: [String] = []
        if let f = fontName { lines.append("set font to \(AS.str(f))") }
        if let s = fontSize { lines.append("set size to \(s)") }
        if let r = colorR, let g = colorG, let b = colorB {
            lines.append("set color to {\(r * 257), \(g * 257), \(b * 257)}")
        }
        guard !lines.isEmpty else { return "Nothing to set" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    tell object text of shape \(objectIndex)
                        \(lines.joined(separator: "\n                        "))
                    end tell
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Text style updated on slide \(slideIndex) shape \(objectIndex)"
    }

    /// Set the opacity (0–100) of an object on a slide.
    static func setObjectOpacity(documentPath: String, slideIndex: Int, objectIndex: Int, opacity: Int) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set opacity of item \(objectIndex) of slide \(slideIndex) to \(opacity)
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Object \(objectIndex) opacity set to \(opacity)%"
    }

    /// Enable/disable reflection on an object and set its value (0–100).
    static func setObjectReflection(
        documentPath: String,
        slideIndex: Int,
        objectIndex: Int,
        showing: Bool,
        value: Int?
    ) throws -> String {
        var lines = ["set reflection showing of item \(objectIndex) to \(showing)"]
        if let v = value { lines.append("set reflection value of item \(objectIndex) to \(v)") }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    \(lines.joined(separator: "\n                    "))
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Reflection \(showing ? "enabled" : "disabled") on object \(objectIndex)"
    }

    /// Set same transition on every slide in the presentation.
    static func setAllTransitions(
        documentPath: String,
        effect: String,
        duration: Double?,
        autoTransition: Bool?
    ) throws -> String {
        var props = "transition effect:\(effect)"
        if let d = duration { props += ", transition duration:\(d)" }
        if let a = autoTransition { props += ", automatic transition:\(a)" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                repeat with s in slides
                    set transition properties of s to {\(props)}
                end repeat
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Transition '\(effect)' applied to all slides"
    }

    // -------------------------------------------------------------------------
    // MARK: Tables
    // -------------------------------------------------------------------------

    /// Set the value of a table cell (row and column are 1-based).
    static func setTableCell(
        documentPath: String,
        slideIndex: Int,
        tableIndex: Int,
        row: Int,
        column: Int,
        value: String
    ) throws -> String {
        let valueExpr = Double(value) != nil ? value : AS.str(value)
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    set value of cell \(column) of row \(row) of table \(tableIndex) to \(valueExpr)
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Table \(tableIndex) cell [\(row),\(column)] set to \(value)"
    }

    /// Read the value of a table cell.
    static func getTableCell(
        documentPath: String,
        slideIndex: Int,
        tableIndex: Int,
        row: Int,
        column: Int
    ) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    return value of cell \(column) of row \(row) of table \(tableIndex) as text
                end tell
            end tell
        end tell
        """
        return try AppleScriptRunner.run(script)
    }

    /// Set font, size, text color, and background color on a table's full cell range.
    /// Color values are 0–255 RGB, e.g. colorR:255 colorG:0 colorB:0 = red.
    static func setTableStyle(
        documentPath: String,
        slideIndex: Int,
        tableIndex: Int,
        fontName: String?,
        fontSize: Double?,
        textColorR: Int?, textColorG: Int?, textColorB: Int?,
        bgColorR: Int?, bgColorG: Int?, bgColorB: Int?
    ) throws -> String {
        var lines: [String] = []
        if let f = fontName { lines.append("set font name of theRange to \(AS.str(f))") }
        if let s = fontSize { lines.append("set font size of theRange to \(s)") }
        if let r = textColorR, let g = textColorG, let b = textColorB {
            lines.append("set text color of theRange to {\(r * 257), \(g * 257), \(b * 257)}")
        }
        if let r = bgColorR, let g = bgColorG, let b = bgColorB {
            lines.append("set background color of theRange to {\(r * 257), \(g * 257), \(b * 257)}")
        }
        guard !lines.isEmpty else { return "Nothing to set" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    set theRange to cell range of table \(tableIndex)
                    \(lines.joined(separator: "\n                    "))
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Table \(tableIndex) style updated on slide \(slideIndex)"
    }

    /// Sort a table by the specified column (1-based), ascending or descending.
    static func sortTable(
        documentPath: String,
        slideIndex: Int,
        tableIndex: Int,
        columnIndex: Int,
        ascending: Bool
    ) throws -> String {
        let dir = ascending ? "ascending" : "descending"
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    sort table \(tableIndex) by column \(columnIndex) direction \(dir)
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Table \(tableIndex) sorted by column \(columnIndex) \(dir)"
    }

    /// Merge cells in a range (e.g. "A1:B2").
    static func mergeCells(documentPath: String, slideIndex: Int, tableIndex: Int, range: String, unmerge: Bool) throws -> String {
        let action = unmerge ? "unmerge" : "merge"
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    \(action) range \(AS.str(range)) of table \(tableIndex)
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Cells \(range) \(unmerge ? "unmerged" : "merged") in table \(tableIndex)"
    }

    /// Set the row and/or column count of a table.
    static func setTableDimensions(
        documentPath: String,
        slideIndex: Int,
        tableIndex: Int,
        rows: Int?,
        columns: Int?
    ) throws -> String {
        var lines: [String] = []
        if let r = rows    { lines.append("set row count of table \(tableIndex) to \(r)") }
        if let c = columns { lines.append("set column count of table \(tableIndex) to \(c)") }
        guard !lines.isEmpty else { return "Nothing to set" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    \(lines.joined(separator: "\n                    "))
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Table \(tableIndex) dimensions updated"
    }

    // -------------------------------------------------------------------------
    // MARK: Charts
    // -------------------------------------------------------------------------

    /// Add a chart with data to a slide.
    /// rowNames and columnNames are comma-separated strings.
    /// data is a comma-separated list of numbers in row-major order.
    /// chartType: vertical_bar_2d, horizontal_bar_2d, pie_2d, line_2d, area_2d, scatterplot_2d, etc.
    static func addChartWithData(
        documentPath: String,
        slideIndex: Int,
        chartType: String,
        rowNames: String,
        columnNames: String,
        data: String,
        groupBy: String?
    ) throws -> String {
        let rows = rowNames.split(separator: ",").map { AS.str($0.trimmingCharacters(in: .whitespaces)) }.joined(separator: ", ")
        let cols = columnNames.split(separator: ",").map { "\"\($0.trimmingCharacters(in: .whitespaces))\"" }.joined(separator: ", ")
        let vals = data.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
        let group = groupBy == "row" ? "group by chart row" : "group by chart column"
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    add chart ¬
                        row names {\(rows)} ¬
                        column names {\(cols)} ¬
                        data {\(vals)} ¬
                        type \(chartType) ¬
                        \(group)
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "\(chartType) chart added to slide \(slideIndex)"
    }

    // -------------------------------------------------------------------------
    // MARK: Media
    // -------------------------------------------------------------------------

    /// Replace the image file of an existing image object on a slide.
    static func replaceImage(documentPath: String, slideIndex: Int, imageIndex: Int, newImagePath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set file name of image \(imageIndex) of slide \(slideIndex) to POSIX file \(AS.str(newImagePath))
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Image \(imageIndex) on slide \(slideIndex) replaced"
    }

    /// Set volume (0–100) and/or repetition on a movie object.
    static func setMovieProperties(
        documentPath: String,
        slideIndex: Int,
        movieIndex: Int,
        volume: Int?,
        loop: String?
    ) throws -> String {
        var lines: [String] = []
        if let v = volume { lines.append("try\n set movie volume of movie \(movieIndex) to \(v)\n set res to res & \"volume=ok \"\n on error e\n set res to res & \"volume=refused \"\n end try") }
        if let l = loop   { lines.append("try\n set repetition method of movie \(movieIndex) to \(l)\n set res to res & \"loop=ok \"\n on error e\n set res to res & \"loop=refused \"\n end try") }
        guard !lines.isEmpty else { return "Nothing to set" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            set res to ""
            tell kDoc
                tell slide \(slideIndex)
                    \(lines.joined(separator: "\n                    "))
                end tell
            end tell
            save kDoc
            return res
        end tell
        """
        let r = try AppleScriptRunner.run(script).trimmingCharacters(in: .whitespacesAndNewlines)
        return "Movie \(movieIndex): \(r)" + (r.contains("refused") ? " (Keynote refused a property; nothing else was affected)" : "")
    }

    /// Set volume (0–100) and/or repetition on an audio clip.
    static func setAudioProperties(
        documentPath: String,
        slideIndex: Int,
        audioIndex: Int,
        volume: Int?,
        loop: String?
    ) throws -> String {
        var lines: [String] = []
        if let v = volume { lines.append("set clip volume of audio clip \(audioIndex) to \(v)") }
        if let l = loop   { lines.append("set repetition method of audio clip \(audioIndex) to \(l)") }
        guard !lines.isEmpty else { return "Nothing to set" }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    \(lines.joined(separator: "\n                    "))
                end tell
            end tell
            save kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Audio clip \(audioIndex) properties updated"
    }

    // -------------------------------------------------------------------------
    // MARK: Password
    // -------------------------------------------------------------------------

    static func setPassword(documentPath: String, password: String, hint: String?) throws -> String {
        let hintPart = hint.map { " hint \(AS.str($0))" } ?? ""
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            set password \(AS.str(password)) to kDoc\(hintPart) saving in keychain false
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Password set on presentation"
    }

    static func removePassword(documentPath: String, password: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            remove password \(AS.str(password)) from kDoc
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Password removed from presentation"
    }

    // -------------------------------------------------------------------------
    // MARK: Presenter Notes (bulk)
    // -------------------------------------------------------------------------

    /// Read presenter notes from every slide.
    static func getAllPresenterNotes(documentPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set output to ""
                repeat with i from 1 to count of slides
                    set output to output & "Slide " & i & ": " & (presenter notes of slide i as text) & "\n"
                end repeat
                return output
            end tell
        end tell
        """
        return try AppleScriptRunner.run(script)
    }

    // -------------------------------------------------------------------------
    // MARK: Export (enhanced)
    // -------------------------------------------------------------------------

    /// Export to PDF with quality and comment options.
    static func exportPDF(
        documentPath: String,
        exportPath: String,
        imageQuality: String?,
        skipSlides: Bool?,
        includeComments: Bool?
    ) throws -> String {
        let quality  = imageQuality ?? "Best"
        let skip     = skipSlides ?? false
        let comments = includeComments ?? false
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            export kDoc to POSIX file \(AS.str(exportPath)) as PDF ¬
                with properties {PDF image quality:\(quality), skipped slides:\(skip), include comments:\(comments)}
        end tell
        """
        try AppleScriptRunner.run(script, timeout: 60)
        return "Exported PDF to \(exportPath)"
    }

    /// Export slides as individual image files (PNG, JPEG, or TIFF).
    static func exportImages(
        documentPath: String,
        exportPath: String,
        format: String?
    ) throws -> String {
        let fmt = format?.uppercased() ?? "PNG"
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            export kDoc to POSIX file \(AS.str(exportPath)) ¬
                as slide images with properties {image format:\(fmt)}
        end tell
        """
        try AppleScriptRunner.run(script, timeout: 60)
        return "Slides exported as \(fmt) images to \(exportPath)"
    }

    /// Export as QuickTime movie with codec, resolution and framerate options.
    static func exportMovie(
        documentPath: String,
        exportPath: String,
        resolution: String?,
        codec: String?,
        fps: String?
    ) throws -> String {
        let res   = resolution ?? "format1080p"
        let codec = codec      ?? "h264"
        let fps   = fps        ?? "FPS30"
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            export kDoc to POSIX file \(AS.str(exportPath)) ¬
                as QuickTime movie with properties ¬
                {movie format:\(res), movie codec:\(codec), movie framerate:\(fps)}
        end tell
        """
        try AppleScriptRunner.run(script, timeout: 120)
        return "Exported movie to \(exportPath) [\(res) / \(codec) / \(fps)]"
    }

    /// Force-save the document to its original path.
    /// Use this after a batch of edits, especially when the file lives in a
    /// cloud-synced folder (Box, Dropbox, iCloud) where implicit `save` can fail silently.
    static func savePresentation(documentPath: String) throws -> String {
        let path = try Paths.existing(documentPath, what: "Presentation")
        // A plain save keeps Keynote's idea of the file in step with the disk. `save doc in <its own path>` is a Save As onto itself:
        // Keynote then sees its own write as an outside change and the NEXT save raises a modal "file has been changed by another application".
        // Saving by path is only the fallback, for a file that refuses a plain save (for example a cloud-synced one).
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(path)))
            try
                save kDoc
                return "saved"
            on error
                save kDoc in POSIX file \(AS.str(path))
                return "saved by path"
            end try
        end tell
        """
        let result = try AppleScriptRunner.run(script)
        return result == "saved by path" ? "Saved to \(path) (by path, because a plain save was refused)" : "Saved successfully to \(path)"
    }

    /// Save the document to a NEW local path (use this to escape cloud-sync issues).
    /// Saves a copy to localPath, leaving the original untouched.
    static func savePresentationAs(documentPath: String, localPath: String) throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            set theDoc to kDoc
            save theDoc in POSIX file \(AS.str(localPath))
            return "saved"
        end tell
        """
        try AppleScriptRunner.run(script)
        return "Saved copy to \(localPath)"
    }

    /// Remove bullet formatting from a body placeholder text item by replacing it with a
    /// free-form text box at the same position. Free-form text boxes do not inherit
    /// the theme's bullet paragraph style.
    /// objectIndex is 1-based; the index refers to the text item (body placeholder) to replace.
    static func removeBullets(documentPath: String, slideIndex: Int, objectIndex: Int) throws -> String {
        // Step 1: read the item's current content, position, and font
        let readScript = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                set theItem to text item \(objectIndex) of slide \(slideIndex)
                set txt to object text of theItem
                set pos to position of theItem
                set w to width of theItem
                set h to height of theItem
                -- Read font from first paragraph if available
                set fName to "HelveticaNeue"
                set fSize to 36
                try
                    tell object text of theItem
                        set fName to font of paragraph 1
                        set fSize to size of paragraph 1
                    end tell
                end try
                return (item 1 of pos as text) & "|" & (item 2 of pos as text) & "|" & (w as text) & "|" & (h as text) & "|" & fName & "|" & (fSize as text) & "|" & txt
            end tell
        end tell
        """
        let raw = try AppleScriptRunner.run(readScript, timeout: 15)
        let parts = raw.components(separatedBy: "|")
        guard parts.count >= 7 else {
            throw NSError(domain: "KeynoteMCP", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not read text item properties"])
        }
        let px = parts[0], py = parts[1], pw = parts[2], ph = parts[3]
        let fontName = parts[4], fontSize = parts[5]
        let content = parts[6...].joined(separator: "|")
        let safeContent = content
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\" & return & \"")
            .replacingOccurrences(of: "\n", with: "\" & return & \"")

        // Step 2: clear the body placeholder (removes bullet source) and add a free-form text box
        let replaceScript = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(documentPath, what: "Presentation"))))
            tell kDoc
                tell slide \(slideIndex)
                    set object text of text item \(objectIndex) to ""
                    set nb to make new text item at end with properties {width:\(pw), height:\(ph)}
                    set object text of nb to \(AS.str(safeContent))
                    set position of nb to {\(px), \(py)}
                    tell object text of nb
                        set font of every paragraph to \(AS.str(fontName))
                        set size of every paragraph to \(fontSize)
                    end tell
                end tell
                save
            end tell
        end tell
        """
        try AppleScriptRunner.run(replaceScript, timeout: 20)
        return "Bullets removed from text item \(objectIndex) on slide \(slideIndex)"
    }

    /// Remove all build-in animations from a specific object (or all objects if objectIndex=0).
    /// NOTE: Keynote does not expose build animations via AppleScript. This method
    /// is a no-op placeholder — use UIAutomationBridge.addBuildAnimation instead.
    static func removeBuildAnimations(documentPath: String, slideIndex: Int, objectIndex: Int) throws -> String {
        throw KeynoteMCPError("remove_build_animations is not supported: Keynote's scripting interface cannot read or clear builds. Delete the build in Keynote's Animate panel, or rebuild the slide with build_deck, which creates slides without builds.")
    }
}
