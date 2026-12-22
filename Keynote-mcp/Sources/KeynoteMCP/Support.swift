import MCP
import Foundation
import AppKit

// MARK: - Errors

struct KeynoteMCPError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - AppleScript literal helpers

/// Everything that turns a Swift value into AppleScript source goes through here,
/// so user text can never break (or inject into) a script.
enum AS {
    /// A safe AppleScript string expression, e.g. `"a" & linefeed & "b"`.
    static func str(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\" & linefeed & \""
            case "\r": out += "\" & return & \""
            case "\t": out += "\" & tab & \""
            default: out.unicodeScalars.append(ch)
            }
        }
        return "\"\(out)\""
    }

    /// Allow only simple words (enum names, format names). Throws otherwise.
    static func token(_ s: String, what: String) throws -> String {
        let ok = !s.isEmpty && s.count <= 40 && s.range(of: "^[A-Za-z][A-Za-z0-9 _-]*$", options: .regularExpression) != nil
        guard ok else { throw KeynoteMCPError("Invalid \(what): '\(s)'. Use letters, digits and spaces only.") }
        return s
    }

    static func token(_ s: String, what: String, allowed: [String]) throws -> String {
        guard let hit = allowed.first(where: { $0.lowercased() == s.lowercased() }) else {
            throw KeynoteMCPError("Invalid \(what): '\(s)'. Allowed: \(allowed.joined(separator: ", ")).")
        }
        return hit
    }

    /// 0...255 colour channel to Keynote's 16-bit channel.
    static func ch16(_ v: Int) -> Int { max(0, min(255, v)) * 257 }

    static func num(_ d: Double) -> String {
        d.isFinite ? (d == d.rounded() ? String(Int(d)) : String(format: "%.3f", d)) : "0"
    }
}

// MARK: - Paths

enum Paths {
    /// Expand ~, make absolute and resolve symlinks with realpath(3), the same form Keynote reports
    /// (Foundation's resolvingSymlinksInPath would turn /private/tmp back into /tmp).
    static func normalize(_ p: String) -> String {
        let expanded = (p as NSString).expandingTildeInPath
        let abs = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
        let std = URL(fileURLWithPath: abs).standardizedFileURL.path
        func real(_ path: String) -> String? {
            guard let r = realpath(path, nil) else { return nil }
            defer { free(r) }
            return String(cString: r)
        }
        if let r = real(std) { return r }
        // Path doesn't exist yet: resolve the nearest existing parent, keep the rest.
        var tail: [String] = []
        var cur = std
        while cur != "/" {
            tail.insert((cur as NSString).lastPathComponent, at: 0)
            cur = (cur as NSString).deletingLastPathComponent
            if let r = real(cur) { return ([r] + tail).joined(separator: r == "/" ? "" : "/").replacingOccurrences(of: "//", with: "/") }
        }
        return std
    }

    /// A path that must already exist (inputs).
    static func existing(_ p: String, what: String) throws -> String {
        let n = normalize(p)
        guard FileManager.default.fileExists(atPath: n) else {
            throw KeynoteMCPError("\(what) not found: \(p)")
        }
        return n
    }

    /// An output path; parent directory is created, the file itself may or may not exist.
    static func output(_ p: String, ext: String? = nil) throws -> String {
        var n = normalize(p)
        if let ext, (n as NSString).pathExtension.lowercased() != ext { n += ".\(ext)" }
        let dir = (n as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Keynote hangs on a save dialog for an unwritable folder, so refuse up front
        if !FileManager.default.isWritableFile(atPath: dir) { throw KeynoteMCPError("The folder '\(dir)' is not writable. Choose another output_path (for example inside your home folder).") }
        return n
    }
}

// MARK: - Which Keynote

/// Targets Keynote by bundle id. Some Macs have both the free Keynote and
/// "Keynote Creator Studio"; a plain `tell application "Keynote"` can pick either.
/// Override with env KEYNOTE_MCP_APP = free | creator | <bundle id>.
enum KeynoteApp {
    static let freeID = "com.apple.iWork.Keynote"
    static let creatorID = "com.apple.Keynote"

    static let bundleID: String = {
        let env = ProcessInfo.processInfo.environment["KEYNOTE_MCP_APP"]?.trimmingCharacters(in: .whitespaces) ?? ""
        switch env.lowercased() {
        case "free": return freeID
        case "creator": return creatorID
        case "": break
        default: return env
        }
        let ws = NSWorkspace.shared
        if ws.urlForApplication(withBundleIdentifier: freeID) != nil { return freeID }
        if ws.urlForApplication(withBundleIdentifier: creatorID) != nil { return creatorID }
        return freeID
    }()

    static var ref: String { "application id \"\(bundleID)\"" }

    static var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }

    static var versionString: String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let b = Bundle(url: url) else { return "not installed" }
        return (b.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
    }
}

// MARK: - Script prelude (handlers every script can call with `my ...`)

enum Prelude {
    static var source: String {
        """
        on kn_same(a, b)
            ignoring case
                return (a is b)
            end ignoring
        end kn_same

        on kn_find(p)
            tell \(KeynoteApp.ref)
                repeat with i from 1 to (count of documents)
                    try
                        set fp to POSIX path of (file of document i as alias)
                        if my kn_same(fp, p) then return document i
                    end try
                end repeat
            end tell
            return missing value
        end kn_find

        on kn_open(p)
            set d to my kn_find(p)
            if d is not missing value then return d
            tell \(KeynoteApp.ref) to open (POSIX file p)
            repeat 60 times
                set d to my kn_find(p)
                if d is not missing value then return d
                delay 0.25
            end repeat
            error "Keynote did not open " & p & ". Is the file valid, and is Keynote free of open dialogs?"
        end kn_open

        on kn_layout(d, nm)
            tell \(KeynoteApp.ref)
                set names to {}
                repeat with l in slide layouts of d
                    if (name of l) is nm then return l
                    set end of names to (name of l)
                end repeat
                set AppleScript's text item delimiters to ", "
                error "No layout named '" & nm & "'. Available: " & (names as text)
            end tell
        end kn_layout

        on kn_sweep()
            -- close leftover import documents created by this server (their names start with kmcp-); never touches user documents
            tell \(KeynoteApp.ref)
                repeat with i from (count of documents) to 1 by -1
                    try
                        if (name of document i) starts with "kmcp-" then close document i saving no
                    end try
                end repeat
            end tell
        end kn_sweep

        on kn_front()
            tell \(KeynoteApp.ref)
                if (count of documents) is 0 then error "No Keynote document is open."
                return front document
            end tell
        end kn_front
        """
    }
}


/// Which tools are advertised. Every advertised tool costs the agent tokens on every turn, so the default is the focused set.
enum ToolProfile {
    static let core: Set<String> = [
        "build_deck", "lint_deck", "convert_to_keynote", "doctor",
        "list_presentations", "open_presentation", "create_presentation", "close_presentation", "save_presentation",
        "get_presentation_info", "get_all_slides", "get_slide_content", "get_all_presenter_notes",
        "add_slide", "delete_slide", "duplicate_slide", "list_layouts", "set_slide_layout",
        "set_slide_content", "set_presenter_notes", "add_text_box", "add_image", "replace_image",
        "set_object_position", "set_theme", "list_themes", "set_slide_transition",
        "export_pdf", "export_images", "start_slideshow", "stop_slideshow", "list_animations", "animate_deck"
    ]
    /// KEYNOTE_MCP_TOOLS: "core" (default), "full", or "core,add_video,set_table_cell" to add named tools to core.
    static func filter(_ all: [Tool]) -> [Tool] {
        let mode = (ProcessInfo.processInfo.environment["KEYNOTE_MCP_TOOLS"] ?? "core").trimmingCharacters(in: .whitespaces)
        if mode.lowercased() == "full" { return all }
        var allowed = core
        for extra in mode.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where extra.lowercased() != "core" && !extra.isEmpty { allowed.insert(extra) }
        return all.filter { allowed.contains($0.name) }
    }
}
