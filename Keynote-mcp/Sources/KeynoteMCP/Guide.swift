import MCP
import Foundation

/// What a model needs to use this server well, delivered through the MCP protocol itself
/// (server instructions, prompts, resources) so any client or model gets the same kickstart.
enum Guide {
    static let version = "1.1.0"

    static let instructions = """
    keynote-mcp controls Apple Keynote on this Mac and can design whole decks.

    WORKFLOW (follow it):
    1. If anything fails or this is a new machine, call `doctor` first. It reports which Keynote is targeted, permissions and speed.
    2. To CREATE a deck, do not stack many add_* calls. Write ONE deck spec and call `build_deck` (read resource keynote://reference/deck-spec). Order: `lint_deck` (instant, no Keynote) -> fix every error -> `build_deck` with `preview_dir` -> LOOK at the preview PNGs -> adjust the spec -> rebuild. The spec is saved beside the .key as <name>.deck.json so you can edit and rebuild.
    3. To EDIT a deck that already exists, use the set_*/add_* tools. Each takes `document_path`; edits are saved automatically.
    4. Housekeeping: `list_presentations` shows open decks, `close_presentation` closes one. build_deck closes the old copy of a deck before rebuilding it.

    DESIGN RULES: one idea per slide; text 24pt or larger on a 1920x1080 canvas; titles under ~8 words; at most ~40 words per slide; strong contrast; consistent margins (96pt) and gaps (24/32pt); prefer cards (styled stacks), grids and real images over bullet lists; use the theme tokens ($bg, $surface, $text, $muted, $accent) instead of raw hex so the deck stays consistent.

    NOTES: Keynote cannot create shape fills, slide backgrounds or images through AppleScript, which is why build_deck writes a styled file and has Keynote import it. Do not call remove_build_animations (unsupported).
    """

    static let prompts: [Prompt] = [
        Prompt(name: "design_deck", title: "Design a deck", description: "Plan, build and polish a complete Keynote deck.",
               arguments: [.init(name: "topic", description: "What the deck is about", required: true),
                           .init(name: "audience", description: "Who will see it", required: false),
                           .init(name: "slides", description: "How many slides (default 8)", required: false),
                           .init(name: "style", description: "midnight, paper, ink or daylight (default midnight)", required: false),
                           .init(name: "output_path", description: "Where to save the .key", required: false)]),
        Prompt(name: "polish_deck", title: "Polish an existing deck spec", description: "Lint a deck spec and fix every layout problem.",
               arguments: [.init(name: "spec_path", description: "Path to a .deck.json", required: true)]),
        Prompt(name: "check_setup", title: "Check setup", description: "Diagnose permissions and Keynote targeting.")
    ]

    static func prompt(_ name: String, _ a: [String: String]) -> GetPrompt.Result? {
        switch name {
        case "design_deck":
            let topic = a["topic"] ?? "the topic"
            let n = a["slides"] ?? "8"
            let style = a["style"] ?? "midnight"
            let out = a["output_path"] ?? "~/Desktop/Deck.key"
            return .init(description: "Design a deck", messages: [.user(.text(text: """
            Design a \(n)-slide Keynote deck about: \(topic). Audience: \(a["audience"] ?? "a general audience"). Theme preset: \(style). Save to \(out).
            1. Read keynote://reference/deck-spec and keynote://guide/workflow.
            2. Outline the story first (one idea per slide), then write ONE deck spec (JSON) with speaker notes on every slide.
            3. Run lint_deck and fix every error and warning.
            4. Run build_deck with preview_dir set, look at the preview images, and fix anything that looks off. Repeat until it is clean.
            5. Reply with the path of the .key and a one-line summary per slide.
            """))])
        case "polish_deck":
            return .init(description: "Polish a deck", messages: [.user(.text(text: "Run lint_deck with spec_path \(a["spec_path"] ?? "<spec_path>"), fix every issue by editing the spec, then build_deck with a preview_dir and check the images. Report what you changed."))])
        case "check_setup":
            return .init(description: "Check setup", messages: [.user(.text(text: "Run the doctor tool and explain in plain words anything that needs fixing, with the exact steps."))])
        default: return nil
        }
    }

    static let resources: [Resource] = [
        Resource(name: "Workflow guide", uri: "keynote://guide/workflow", description: "How to use keynote-mcp well", mimeType: "text/markdown"),
        Resource(name: "Deck spec reference", uri: "keynote://reference/deck-spec", description: "Every field build_deck understands", mimeType: "text/markdown"),
        Resource(name: "Example deck spec", uri: "keynote://examples/pitch-deck", description: "A small, complete, lint-clean example", mimeType: "application/json")
    ]

    static func read(_ uri: String) -> String? {
        switch uri {
        case "keynote://guide/workflow": return instructions
        case "keynote://reference/deck-spec": return DesignTools.specHelp
        case "keynote://examples/pitch-deck": return example
        default: return nil
        }
    }

    static let example = """
    {
      "title": "Example",
      "output_path": "~/Desktop/Example.key",
      "canvas": "16:9",
      "theme": { "preset": "midnight" },
      "slides": [
        { "notes": "Open with the one-line promise.",
          "layout": { "dir": "v", "justify": "center", "gap": 28, "padding": 120 },
          "elements": [
            { "text": "A clear promise", "size": "display", "weight": "bold", "font": "heading" },
            { "text": "One supporting line, in a quieter colour.", "size": "subtitle", "color": "$muted" } ] },
        { "notes": "Three reasons, each a card.",
          "layout": { "dir": "v", "gap": 28, "padding": [84, 96] },
          "elements": [
            { "text": "WHY IT MATTERS", "size": "label", "weight": "bold", "color": "$accent", "tracking": 3 },
            { "text": "Three things to remember", "size": "title", "weight": "bold" },
            { "type": "grid", "cols": 3, "gap": 32, "h": 560, "rowHeight": "fill", "children": [
              { "type": "stack", "gap": 16, "padding": 44, "fill": "$surface", "stroke": "$line", "radius": "lg", "children": [
                { "type": "shape", "fill": "$accent", "w": 72, "h": 8, "radius": 4 },
                { "text": "First", "size": "heading", "weight": "bold", "h": "auto" },
                { "text": "A short sentence that earns its place.", "size": "subtitle", "color": "$muted", "h": "fill", "autofit": true } ] },
              { "type": "stack", "gap": 16, "padding": 44, "fill": "$surface", "stroke": "$line", "radius": "lg", "children": [
                { "type": "shape", "fill": "$accent2", "w": 72, "h": 8, "radius": 4 },
                { "text": "Second", "size": "heading", "weight": "bold", "h": "auto" },
                { "text": "Another short sentence.", "size": "subtitle", "color": "$muted", "h": "fill", "autofit": true } ] },
              { "type": "stack", "gap": 16, "padding": 44, "fill": "$surface", "stroke": "$line", "radius": "lg", "children": [
                { "type": "shape", "fill": "$accent3", "w": 72, "h": 8, "radius": 4 },
                { "text": "Third", "size": "heading", "weight": "bold", "h": "auto" },
                { "text": "And one more.", "size": "subtitle", "color": "$muted", "h": "fill", "autofit": true } ] } ] } ] }
      ]
    }
    """
}

/// Command-line helpers so setup works without any MCP client: `keynote-mcp --setup`.
enum CLI {
    /// Returns true if a flag was handled (the server should not start).
    static func handle(_ args: [String]) -> Bool {
        guard args.count > 1 else { return false }
        func out(_ s: String) { print(s) }
        switch args[1] {
        case "--version", "-v": out("keynote-mcp \(Guide.version)")
        case "--doctor": out(DesignTools.doctor())
        case "--setup":
            out("keynote-mcp \(Guide.version) setup\n")
            out("Step 1 of 2: asking macOS for permission to control Keynote. If a dialog appears, click OK.")
            out(DesignTools.doctor())
            out("\nStep 2 of 2: connect an AI client. Run ./install.sh to connect every agent found on this Mac (see docs/CONNECT.md),")
            out("or paste this into any MCP client's config:\n")
            out(config(for: "generic"))
        case "--print-config": out(config(for: args.count > 2 ? args[2] : "generic"))
        case "--help", "-h":
            out("""
            keynote-mcp \(Guide.version): an MCP server that controls and designs Keynote.
              keynote-mcp               run the server on stdio (what MCP clients do)
              keynote-mcp --setup       check permissions and print connection config
              keynote-mcp --doctor      diagnose Keynote targeting and permissions
              keynote-mcp --print-config [client]   JSON snippet for a client
              keynote-mcp --version
            Environment: KEYNOTE_MCP_APP=free|creator|<bundle id> chooses which Keynote; KEYNOTE_MCP_DEBUG=1 saves the last script to /tmp.
            """)
        default: return false
        }
        return true
    }

    static func config(for client: String) -> String {
        let bin = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
        let path = bin.hasPrefix("/") ? bin : FileManager.default.currentDirectoryPath + "/" + bin
        return """
        {
          "mcpServers": {
            "keynote-mcp": { "command": "\(path)", "args": [] }
          }
        }
        """
    }
}
