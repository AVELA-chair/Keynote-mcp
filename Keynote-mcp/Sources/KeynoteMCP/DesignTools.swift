import MCP
import Foundation
import ApplicationServices
import AppKit

/// Design-and-hygiene tools: build whole styled decks in one call, lint them, manage open documents, diagnose setup.
enum DesignTools {
    static let names: Set<String> = ["build_deck", "lint_deck", "convert_to_keynote", "list_presentations", "close_presentation", "list_animations", "animate_deck", "doctor", "list_layouts", "set_slide_layout"]

    private static func prop(_ type: String, _ d: String) -> Value { .object(["type": .string(type), "description": .string(d)]) }
    private static func schema(_ p: [String: Value], required: [String] = []) -> Value {
        var o: [String: Value] = ["type": .string("object"), "properties": .object(p)]
        if !required.isEmpty { o["required"] = .array(required.map { .string($0) }) }
        return .object(o)
    }

    static let specHelp = """
    Deck spec (JSON). Units are points on the canvas (default 1920x1080). Colours: "#RRGGBB", "#RRGGBBAA", "clear" or "$token".
    {
     "title": "Deck", "output_path": "/path/Deck.key",
     "canvas": "16:9" | "4:3" | "16:10" | "9:16" | "1:1" | "4:5" | {"width":1920,"height":1080},
     "theme": {"preset":"midnight|paper|ink|daylight", "colors":{"bg":"#..","text":"#..","accent":"#.."}, "fonts":{"heading":"Helvetica Neue","body":"Helvetica Neue"}},
     "slides": [{
       "background": "$bg" | {"from":"#..","to":"#..","angle":90},
       "notes": "speaker notes",
       "layout": {"dir":"v|h","gap":24,"padding":96,"align":"start|center|end|stretch","justify":"start|center|end|between"},   // optional: auto-layout the elements
       "elements": [ ...nodes... ] }]
    }
    Nodes (type is inferred): 
     text   {"text":"Hello" | ["para 1","para 2"] | [[{"text":"a","color":"$accent","bold":true},{"text":" b"}]], "size":"title|heading|subtitle|body|label|caption|micro"|number, "weight":"bold","color":"$text","align":"left|center|right","valign":"top|middle|bottom","font":"heading|body|Name","lineHeight":1.1,"tracking":2,"upper":true,"autofit":true,"maxLines":2}
     shape  {"shape":"rect|roundRect|ellipse|pill|circle","fill":"$surface"|{gradient},"stroke":"$line","strokeWidth":1,"radius":24|"md","opacity":1,"shadow":true, "text":"label"}
     image  {"image":"/abs/path.png","fit":"cover|contain","radius":28,"focus":[0.5,0.3],"alt":"description"}   (animated .gif files stay animated)
     video  {"video":"/abs/clip.mp4","w":960,"loop":true,"volume":0}   (.mov/.mp4/.m4v; sized like an image by the clip's aspect ratio; starts on click, Keynote cannot script autoplay)
    Animations (any element): "anim":"fade"  or  "anim":{"effect":"fade|appear|wipe|fly|zoom|blinds|iris|pivot|flip|drop|spin|pop|expand","on":"click|with|after","delay":0,"duration":0.5,"from":"left|right|top|bottom"}
      Text with several paragraphs ("line one\\nline two"): add "by":"paragraph" to reveal one paragraph per step ("each":"click|with|after" sets how the later ones start).
      Plays in document order. on: click (default) = next click; with = together with the previous one; after = when the previous one finishes.
      A stack/grid/layer with anim appears as ONE object (the whole card, one click). "group":false animates only its own fill; give the children their own anim.
      Children of an animated card cannot animate separately. Inspect the result with list_animations. Videos cannot be animated.
     stack  {"dir":"v|h","gap":16,"padding":[24,32],"align":"stretch","justify":"between","children":[...], plus shape styling: fill, stroke, radius, shadow}   (a card = a styled stack)
     grid   {"cols":3 | "minCell":320,"gap":24,"rowHeight":"fill"|number,"children":[...]}
     layer  {"children":[...]}   absolute positioning: children use x,y,w,h
     table  {"rows":[["Space","Cost"],["Small","Free"]],"colWidths":[2,1],"rowHeight":64,"zebra":true,"colAlign":["left","right"],"emphasisColumn":1}
     spacer {"h":24}
    Sizing on any node: w,h as points | "50%" | "auto" | "fill"; "flex":2 shares leftover space; "aspect":1.5; "alignSelf"; "minW","minH"; absolute: x,y inside a layer.
    """

    static let definitions: [Tool] = [
        Tool(name: "build_deck",
             description: "Design and build a complete, styled Keynote deck in ONE call: auto-layout (stack/grid/layer), design tokens, measured and auto-fitted text, rounded/cover-cropped images, fills, gradients, strokes, shadows, tables, backgrounds and speaker notes. Layout is checked first by a design linter (overflow, overlap, contrast, tiny type, off-slide). Returns the issues found and timings. The spec is saved next to the .key as <name>.deck.json so the deck can be edited and rebuilt. Use this instead of many add_* calls. " + specHelp,
             inputSchema: schema([
                "spec": prop("object", "The deck spec (see description). Alternative: spec_path."),
                "spec_path": prop("string", "Path to a deck spec .json file (alternative to spec)."),
                "output_path": prop("string", "Where to save the .key (also accepted inside the spec)."),
                "strict": prop("boolean", "If true, refuse to build when the linter finds errors. Default false."),
                "keep_open": prop("boolean", "Leave the finished deck open in Keynote. Default true."),
                "preview_dir": prop("string", "If set, export slide PNGs here so you can look at the result."),
                "dry_run": prop("boolean", "Only lay out and lint; do not touch Keynote.")
             ])),
        Tool(name: "lint_deck",
             description: "Instantly lay out a deck spec and return design problems (text overflow, overlaps, contrast, tiny type, off-slide, missing images/fonts) without touching Keynote. Use it to iterate on a design before building.",
             inputSchema: schema(["spec": prop("object", "The deck spec."), "spec_path": prop("string", "Path to a spec .json file.")])),
        Tool(name: "convert_to_keynote",
             description: "Import a .pptx/.ppt/.potx/.odp and save it as a .key. Checks the file first and says exactly what is wrong (damaged, not really a pptx, HTML download, empty). Speaker notes, which make Keynote refuse some pptx files, are removed for the import and restored as presenter notes.",
             inputSchema: schema(["input_path": prop("string", "Path of the file to import."), "output_path": prop("string", "Where to save the .key."), "keep_open": prop("boolean", "Leave it open in Keynote. Default false.")], required: ["input_path", "output_path"])),
        Tool(name: "list_presentations",
             description: "List the documents currently open in Keynote (name, path, slide count).",
             inputSchema: schema([:])),
        Tool(name: "close_presentation",
             description: "Close an open presentation. Edits made by this server are already saved, so closing is safe.",
             inputSchema: schema(["document_path": prop("string", "Path of the .key to close."), "save": prop("boolean", "Save before closing. Default false (the tools save after every edit).")], required: ["document_path"])),
        Tool(name: "list_layouts",
             description: "List the slide layouts (Keynote's 'masters') in a presentation's theme, with what each holds, and which layout each slide uses. Use the names with add_slide and set_slide_layout.",
             inputSchema: schema(["document_path": prop("string", "Path of the .key.")], required: ["document_path"])),
        Tool(name: "set_slide_layout",
             description: "Change the layout (master) of an existing slide, e.g. 'Title & Photo', 'Section', 'Blank'. Unknown names return the list of valid ones. Existing text is kept where the new layout has a matching placeholder.",
             inputSchema: schema(["document_path": prop("string", "Path of the .key."), "slide_index": prop("integer", "1-based slide number."), "layout": prop("string", "Layout name, from list_layouts.")], required: ["document_path", "slide_index", "layout"])),
        Tool(name: "list_animations",
             description: "List the build animations in a saved .key: per slide, in play order, with effect, trigger (on click / with previous / after previous), duration and delay. Reads the saved file, so it shows what was saved. Animations are created with the \"anim\" field in build_deck specs.",
             inputSchema: schema(["document_path": prop("string", "Path of the .key.")], required: ["document_path"])),
        Tool(name: "animate_deck",
             description: "Add entrance animations to a whole EXISTING .pptx deck in one call, saved as a new .key or .pptx. Titles and anything in the header band stay on screen; a card builds together with everything on it; a number or bullet builds with its text; the rest follows in reading order. Slides that already animate are left alone unless replace_existing is true. The input file is not changed. To animate a .key, export it to .pptx first. New decks should use the \"anim\" field of build_deck instead.",
             inputSchema: schema([
                "input_path": prop("string", "The .pptx/.potx to animate."),
                "output_path": prop("string", "Where to save: .key (converted with Keynote, speaker notes kept) or .pptx."),
                "effect": prop("string", "fade (default), appear, wipe, fly, zoom, blinds, iris, pivot, flip, drop, spin, pop, expand."),
                "trigger": prop("string", "click (default): one click per item. after: items play by themselves one after another."),
                "duration": prop("number", "Seconds per item. Default 0.5."),
                "keep_top": prop("number", "Fraction of the slide height treated as the title area, never animated. Default 0.2."),
                "replace_existing": prop("boolean", "Replace animations slides already have. Default false."),
                "keep_open": prop("boolean", "Leave the .key open in Keynote. Default false.")
             ], required: ["input_path", "output_path"])),
        Tool(name: "doctor",
             description: "Check the setup: which Keynote is targeted, whether macOS lets this app control it, round-trip speed, and what to fix. Run this first when something fails.",
             inputSchema: schema([:]))
    ]

    // MARK: handling
    static func handle(_ name: String, _ args: [String: Value]) throws -> String {
        switch name {
        case "build_deck", "lint_deck":
            let raw = try specObject(args)
            var o = DeckBuilder.Options()
            o.outputPath = str(args, "output_path")
            o.strict = bool(args, "strict") ?? false
            o.keepOpen = bool(args, "keep_open") ?? true
            o.previewDir = str(args, "preview_dir")
            o.keepPPTX = bool(args, "keep_pptx") ?? false
            o.dryRun = (name == "lint_deck") || (bool(args, "dry_run") ?? false)
            return try DeckBuilder.build(spec: raw, options: o)
        case "convert_to_keynote": return try convert(args)
        case "animate_deck": return try animateDeck(args)
        case "list_presentations": return try listPresentations()
        case "close_presentation": return try close(args)
        case "list_layouts": return try listLayouts(args)
        case "set_slide_layout": return try setLayout(args)
        case "list_animations":
            guard let p = str(args, "document_path") else { throw DispatchError.missingArgument("document_path") }
            return try BuildReader.describe(path: try Paths.existing(p, what: "Presentation"))
        case "doctor": return doctor()
        default: throw DispatchError.unknownTool(name)
        }
    }

    private static func str(_ a: [String: Value], _ k: String) -> String? { if case .string(let s)? = a[k] { return s }; return nil }
    private static func bool(_ a: [String: Value], _ k: String) -> Bool? { if case .bool(let b)? = a[k] { return b }; return nil }

    private static func specObject(_ args: [String: Value]) throws -> [String: Any] {
        if let v = args["spec"] {
            if case .string(let s) = v { return try DeckBuilder.jsonObject(from: s) }
            let data = try JSONEncoder().encode(v)
            return try DeckBuilder.jsonObject(from: try JSONSerialization.jsonObject(with: data))
        }
        if let p = str(args, "spec_path") {
            let path = try Paths.existing(p, what: "Spec file")
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return try DeckBuilder.jsonObject(from: try JSONSerialization.jsonObject(with: data))
        }
        throw DispatchError.missingArgument("spec (or spec_path)")
    }

    private static func convert(_ args: [String: Value]) throws -> String {
        guard let inp = str(args, "input_path"), let outp = str(args, "output_path") else { throw DispatchError.missingArgument("input_path / output_path") }
        let input = try Paths.existing(inp, what: "Input file")
        let out = try Paths.output(outp, ext: "key")
        let keep = bool(args, "keep_open") ?? false
        let tmpName = "kmcp-" + UUID().uuidString.prefix(8).lowercased()
        let work = FileManager.default.temporaryDirectory
        let prep = try PPTXImport.prepare(input: input, workDir: work, baseName: tmpName)
        defer { try? FileManager.default.removeItem(atPath: prep.path); if let d = prep.dir { try? FileManager.default.removeItem(at: d) } }
        try? FileManager.default.removeItem(atPath: out)
        let notesLines = prep.notes.sorted { $0.key < $1.key }.map { "try\n set presenter notes of slide \($0.key) of d to \(AS.str($0.value))\n end try" }.joined(separator: "\n")
        let script = """
        tell \(KeynoteApp.ref)
            set old to my kn_find(\(AS.str(out)))
            if old is not missing value then close old saving no
            my kn_sweep()
            open (POSIX file \(AS.str(prep.path)))
            set d to missing value
            repeat 200 times
                repeat with i from 1 to (count of documents)
                    if (name of document i) contains \(AS.str(tmpName)) then set d to document i
                end repeat
                if d is not missing value then exit repeat
                delay 0.1
            end repeat
            if d is missing value then error "Keynote refused this file even though it is a valid .pptx. Likely causes: a very new PowerPoint-only feature, a password, or a corrupt embedded video or font. Try re-saving it from PowerPoint as .pptx (not Strict Open XML), or remove embedded media."
            try
                \(notesLines)
                save d in POSIX file \(AS.str(out))
                set d to my kn_find(\(AS.str(out)))
                if d is missing value then set d to my kn_front()
                set n to (count of slides of d) as text
                \(keep ? "" : "close d saving no")
                return n
            on error em number en
                try
                    close d saving no
                end try
                error em number en
            end try
        end tell
        """
        let n: String
        do { n = try AppleScriptRunner.run(script, timeout: 120) } catch { DeckBuilder.sweepQuietly(); throw error }
        var msg = "Converted to \(out) (\(n) slides)"
        if prep.strippedNotes { msg += "; speaker notes restored on \(prep.notes.count) slide(s)" }
        return msg
    }

    private static func animateDeck(_ args: [String: Value]) throws -> String {
        guard let inp = str(args, "input_path"), let outp = str(args, "output_path") else { throw DispatchError.missingArgument("input_path / output_path") }
        let input = try Paths.existing(inp, what: "Input file")
        guard ["pptx", "potx"].contains((input as NSString).pathExtension.lowercased()) else {
            throw KeynoteMCPError("animate_deck reads .pptx or .potx. For a .key, use export_presentation to make a .pptx first.")
        }
        let ext = (outp as NSString).pathExtension.lowercased() == "pptx" ? "pptx" : "key"
        let out = try Paths.output(outp, ext: ext)
        if out == input { throw KeynoteMCPError("output_path must differ from input_path, so the original stays as it was.") }

        var o = AnimateDeck.Options()
        var anim: [String: Any] = ["effect": str(args, "effect") ?? "fade", "on": str(args, "trigger") ?? "click"]
        if let d = num(args, "duration") { anim["duration"] = d }
        guard let spec = try AnimParser.parse(anim, path: "animate_deck") else { throw KeynoteMCPError("effect 'none' would add nothing.") }
        o.spec = spec
        if let k = num(args, "keep_top") {
            guard k >= 0, k < 1 else { throw KeynoteMCPError("keep_top is a fraction of the slide height, from 0 up to 1.") }
            o.keepTop = k
        }
        o.replace = bool(args, "replace_existing") ?? false

        let pptx = ext == "pptx" ? out : FileManager.default.temporaryDirectory.appendingPathComponent("kmcp-animated-" + UUID().uuidString.prefix(8).lowercased() + ".pptx").path
        defer { if ext == "key" { try? FileManager.default.removeItem(atPath: pptx) } }
        let reports = try AnimateDeck.animate(input: input, output: pptx, options: o)

        var lines: [String] = []
        if ext == "key" {
            var c: [String: Value] = ["input_path": .string(pptx), "output_path": .string(out)]
            if let k = args["keep_open"] { c["keep_open"] = k }
            lines.append(try convert(c))
        } else {
            lines.append("Saved \(out)")
        }
        lines.append("Animated \(reports.filter { $0.steps > 0 }.count) of \(reports.count) slide(s). Steps per slide: " + reports.map { "\($0.index):\($0.skipped ?? String($0.steps))" }.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }

    private static func num(_ a: [String: Value], _ k: String) -> Double? { if case .double(let d)? = a[k] { return d }; if case .int(let i)? = a[k] { return Double(i) }; return nil }

    private static func int(_ a: [String: Value], _ k: String) -> Int? { if case .int(let i)? = a[k] { return i }; if case .double(let d)? = a[k] { return Int(d) }; return nil }

    private static func listLayouts(_ args: [String: Value]) throws -> String {
        guard let p = str(args, "document_path") else { throw DispatchError.missingArgument("document_path") }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(p, what: "Presentation"))))
            set out to "LAYOUTS" & linefeed
            repeat with l in slide layouts of kDoc
                set out to out & (name of l) & "\\t" & (count of iWork items of l) & linefeed
            end repeat
            set out to out & "SLIDES" & linefeed
            repeat with i from 1 to (count of slides of kDoc)
                set out to out & i & "\\t" & (name of base layout of slide i of kDoc) & linefeed
            end repeat
            return out
        end tell
        """
        let raw = try AppleScriptRunner.run(script, timeout: 30)
        var layouts: [String] = [], slides: [String] = [], mode = ""
        for line in raw.split(separator: "\n").map(String.init) {
            if line == "LAYOUTS" || line == "SLIDES" { mode = line; continue }
            let c = line.components(separatedBy: "\t")
            if mode == "LAYOUTS", c.count >= 2 { layouts.append("  \(c[0])  (\(c[1]) placeholder/shape items)") }
            if mode == "SLIDES", c.count >= 2 { slides.append("  \(c[0]): \(c[1])") }
        }
        return "Layouts available in this theme:\n" + layouts.joined(separator: "\n") + "\n\nLayout used by each slide:\n" + slides.joined(separator: "\n")
    }

    private static func setLayout(_ args: [String: Value]) throws -> String {
        guard let p = str(args, "document_path"), let idx = int(args, "slide_index"), let name = str(args, "layout") else { throw DispatchError.missingArgument("document_path / slide_index / layout") }
        let script = """
        tell \(KeynoteApp.ref)
            set kDoc to my kn_open(\(AS.str(try Paths.existing(p, what: "Presentation"))))
            if \(idx) < 1 or \(idx) > (count of slides of kDoc) then error "Slide \(idx) does not exist; the deck has " & (count of slides of kDoc) & " slide(s)."
            set lay to my kn_layout(kDoc, \(AS.str(name)))
            set base layout of slide \(idx) of kDoc to lay
            save kDoc
            return name of base layout of slide \(idx) of kDoc
        end tell
        """
        let now = try AppleScriptRunner.run(script, timeout: 30)
        return "Slide \(idx) now uses layout '\(now)'."
    }

    private static func listPresentations() throws -> String {
        let script = """
        tell \(KeynoteApp.ref)
            set out to ""
            repeat with i from 1 to (count of documents)
                set d to document i
                set p to ""
                try
                    set p to POSIX path of (file of d as alias)
                end try
                set out to out & (name of d) & "\\t" & p & "\\t" & (count of slides of d) & linefeed
            end repeat
            return out
        end tell
        """
        let raw = try AppleScriptRunner.run(script, timeout: 15)
        if raw.isEmpty { return "No presentations are open." }
        return raw.split(separator: "\n").map { line -> String in
            let p = line.components(separatedBy: "\t")
            return "\(p[0])  |  \(p.count > 1 && !p[1].isEmpty ? p[1] : "(unsaved)")  |  \(p.count > 2 ? p[2] : "?") slides"
        }.joined(separator: "\n")
    }

    private static func close(_ args: [String: Value]) throws -> String {
        guard let p = str(args, "document_path") else { throw DispatchError.missingArgument("document_path") }
        let path = Paths.normalize(p)
        let save = bool(args, "save") ?? false
        let script = """
        tell \(KeynoteApp.ref)
            set d to my kn_find(\(AS.str(path)))
            if d is missing value then return "not open"
            close d saving \(save ? "yes" : "no")
            return "closed"
        end tell
        """
        let r = try AppleScriptRunner.run(script, timeout: 20)
        return r == "closed" ? "Closed \(path)" : "\(path) was not open"
    }

    static func doctor() -> String {
        var lines: [String] = []
        lines.append("Target app: \(KeynoteApp.bundleID) (version \(KeynoteApp.versionString))")
        lines.append("Installed: \(KeynoteApp.installed ? "yes" : "NO. Install Keynote, or set KEYNOTE_MCP_APP=free|creator|<bundle id>")")
        let other = KeynoteApp.bundleID == KeynoteApp.freeID ? KeynoteApp.creatorID : KeynoteApp.freeID
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: other) != nil { lines.append("Also installed: \(other). Set KEYNOTE_MCP_APP to switch.") }
        let t = Date()
        do {
            let r = try AppleScriptRunner.run("tell \(KeynoteApp.ref) to return (count of documents) as text", timeout: 20)
            lines.append("Automation permission: OK (\(r) document(s) open, round trip \(Int(Date().timeIntervalSince(t) * 1000)) ms)")
        } catch {
            lines.append("Automation permission: FAILED. \(error.localizedDescription)")
        }
        if let names = try? AppleScriptRunner.run("tell \(KeynoteApp.ref) to return (name of every document) as text", timeout: 20), !names.isEmpty {
            let stray = names.components(separatedBy: ", ").filter { $0.hasPrefix("kmcp-") }
            if !stray.isEmpty { lines.append("Stray temporary documents open: \(stray.joined(separator: ", ")). Close them with close_presentation (name), or run any build_deck/convert_to_keynote call, which sweeps them.") }
        }
        lines.append("Accessibility (needed only by menu-driven tools: insert_shape, add_3d_object, build animations): \(AXIsProcessTrusted() ? "granted" : "not granted to this process. Enable your terminal/Claude app under Privacy & Security > Accessibility")")
        lines.append("Default font '\(Theme.defaults.bodyFont)': \(TextMetrics.fontInstalled(Theme.defaults.bodyFont) ? "installed" : "missing")")
        lines.append("Design engine: build_deck (native layout, no Keynote needed for lint_deck)")
        return lines.joined(separator: "\n")
    }
}
