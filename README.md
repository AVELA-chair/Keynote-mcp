# keynote-mcp

A free, open-source MCP server that lets an AI **design and control Apple Keynote**. Describe a deck, get a finished, laid-out `.key` file. Built for education: no licence needed beyond the free Keynote app.

```bash
git clone https://github.com/Sablesync/Keynote-mcp.git
cd Keynote-mcp
./install.sh
```

That builds the server, asks macOS for permission to control Keynote, and connects every agent it finds. Restart the agent and ask:

> Use keynote-mcp to design a 6-slide deck about how solar co-ops work.

Needs macOS 13+, Keynote, and Xcode command line tools (`xcode-select --install`). Works with the free Keynote and with Keynote Creator Studio.

## Connect your agent

`./install.sh` finds these and connects them for you. Manual commands are in **[docs/CONNECT.md](docs/CONNECT.md)**.

| Agent | One-line connect |
|---|---|
| Claude Code | `claude mcp add --scope user keynote-mcp -- ~/.local/bin/keynote-mcp` |
| Claude Desktop, Cursor, Windsurf, Gemini CLI | `./install.sh` (edits their `mcpServers` config) |
| Codex CLI | `./install.sh` (adds `[mcp_servers.keynote-mcp]` to `~/.codex/config.toml`) |
| Pi | `pi mcp add keynote-mcp -- ~/.local/bin/keynote-mcp` (Pi 0.99+), or `pi install npm:pi-mcp-adapter` then `./install.sh --client pi` |
| Hermes Agent | `./install.sh --client hermes` (edits `~/.hermes/config.yaml`), then `/reload-mcp` |
| OpenClaw | `openclaw mcp set keynote-mcp '{"command":"~/.local/bin/keynote-mcp","args":[]}'` |
| OpenCode, GitHub Copilot CLI, VS Code | `./install.sh` |
| Zed, Goose, Cline, any other MCP agent | Add a stdio server: command `~/.local/bin/keynote-mcp`, no arguments (see docs/CONNECT.md) |

Remove everything with `./install.sh --uninstall`. Check a connection with `keynote-mcp --doctor`.

## What makes it different

| | |
|---|---|
| **`build_deck`** | One call builds a whole styled deck: auto-layout (stacks, grids, layers), design tokens, measured and auto-fitted text, fills, gradients, strokes, shadows, rounded and cover-cropped images, tables, backgrounds and speaker notes. About 2 to 3 seconds for 11 slides. |
| **`lint_deck`** | An instant design critic (no Keynote needed): text overflow, overlaps, contrast, tiny type, off-slide elements, missing images and fonts. |
| **Self-teaching** | The server sends its own workflow, a spec reference and an example to any connecting model (instructions, prompts, resources). No setup per model. |
| **Safe** | Every value is escaped before it reaches AppleScript. Scripts run in a child process with a hard timeout, one at a time. |
| **Editable** | The deck spec is saved next to the `.key` as `<name>.deck.json`: edit and rebuild. |

Keynote's scripting dictionary cannot create shape fills, backgrounds or images, so `build_deck` writes a styled `.pptx` natively, has Keynote import it, adds speaker notes and saves the `.key`.

## Commands

```
keynote-mcp --setup           check permissions and print connection config
keynote-mcp --doctor          which Keynote is targeted, permissions, speed
keynote-mcp --print-config    JSON snippet for any MCP client
./install.sh --dry-run        preview what the installer would change
./install.sh --uninstall      disconnect every client and remove the binary
make test                     build and run the smoke test (needs Keynote)
```

Manual connection for any client: `claude mcp add keynote-mcp -- /path/to/keynote-mcp`, or paste the output of `keynote-mcp --print-config` into the client's MCP settings.

## Configuration

| Variable | Effect |
|---|---|
| `KEYNOTE_MCP_APP=free\|creator\|<bundle id>` | Which Keynote to drive when both are installed. Default: the free one. |
| `KEYNOTE_MCP_TOOLS=core\|full\|core,add_video,...` | Which tools the server advertises. Default `core` (33 tools, about 4,600 tokens). `full` advertises all 78 (about 11,200 tokens). Extra names are added to core. Unadvertised tools still work if an agent calls them by name. |
| `KEYNOTE_MCP_DEBUG=1` | Saves the last generated AppleScript to `/tmp/keynote-mcp-last.applescript`. |

## Designing a deck

Call `build_deck` with a spec. Read `keynote://reference/deck-spec` (or the tool description) for every field, and `keynote://examples/pitch-deck` for a small complete example.

```json
{ "theme": {"preset": "midnight"}, "output_path": "~/Desktop/Demo.key",
  "slides": [{ "notes": "Open warmly.",
    "layout": {"dir": "v", "gap": 28, "padding": 96},
    "elements": [
      {"text": "WHY NOW", "size": "label", "weight": "bold", "color": "$accent", "tracking": 3},
      {"text": "Places change faster than records do.", "size": "title", "weight": "bold"},
      {"type": "grid", "cols": 3, "gap": 32, "h": 560, "rowHeight": "fill", "children": [
        {"type": "stack", "padding": 44, "fill": "$surface", "radius": "lg", "children": [
          {"text": "Photos flatten a place", "size": "heading", "weight": "bold"}]}]}]}] }
```

Canvas presets: `16:9`, `4:3`, `16:10`, `9:16`, `1:1`, `4:5` or custom. Theme presets: `midnight`, `paper`, `ink`, `daylight`, each overridable.

Recommended loop for a model: **write spec, `lint_deck`, fix, `build_deck` with `preview_dir`, look at the PNGs, adjust, rebuild.**

## Animations

Put `"anim"` on any element in a `build_deck` spec. It is written into the slide as PowerPoint timing, and Keynote imports it as real builds (effect, order, trigger, duration and delay were checked in the saved file).

```json
{"type":"stack","fill":"#EEF3FF","anim":{"effect":"fade","on":"click","duration":0.6},"children":[...]}
```

- Effects: `appear`, `fade`, `wipe`, `fly`, `zoom`, `blinds`, `iris`, `pivot`, `flip`, `drop`, `spin`, `pop`, `expand`. Triggers: `click`, `with` (together with the previous), `after` (when the previous finishes), plus `delay` and `duration` in seconds, and `from` for `wipe`/`fly`.
- A card (stack, grid or layer) with `anim` appears as one group on one click.
- Text with several paragraphs (`"One\nTwo\nThree"`) can reveal one paragraph per step with `"by":"paragraph"`; `"each":"click|with|after"` sets how paragraphs after the first start.
- `list_animations` shows what a saved `.key` contains, per slide in play order.
- `animate_deck` adds animations to a whole existing `.pptx` in one call and saves a `.key` or `.pptx`: titles stay put, cards build as one object, numbered and bulleted rows build together, and slides that already animate are skipped unless `replace_existing` is true. Check the result: the grouping is worked out from where shapes sit.
- `add_build_animation` (one effect on an existing object) drives Keynote's Animate panel, so it needs Accessibility permission and fails with a clear error if the panel isn't found or Keynote and Keynote Creator Studio are both running.

## Layouts (masters) and importing

- `list_layouts` shows every layout in a deck's theme and which layout each slide uses. `set_slide_layout` and `add_slide` take those names; a wrong name returns the valid ones.
- `convert_to_keynote` checks the file first and names the problem (empty, damaged zip, an HTML page saved as .pptx, a .docx renamed, an unsupported type). PowerPoint files with speaker notes, which Keynote refuses, are imported with the notes parts removed and the notes put back as presenter notes.
- Decks made by `build_deck` carry their own simple master, not a Keynote theme's layouts. To use a theme's layouts, create the deck with `create_presentation` and `set_theme`, then `add_slide` / `set_slide_layout`. Editing a layout's own placeholders is not possible: Keynote's scripting does not expose it.

## Known limits

- `add_image` goes through the clipboard and Edit > Paste (Keynote cannot create images by script) and needs Accessibility permission for your terminal or client. Your clipboard is saved and restored. For anything designed, prefer `build_deck`.
- `insert_shape`, `add_3d_object` and `add_build_animation` drive Keynote's menus and can break if Keynote's UI changes or loses focus. `remove_build_animations` is not supported and says so.
- `build_deck` creates new decks; it does not append designed slides to an existing `.key`.

## Available Tools

### Create & Edit
| Tool | Description |
|---|---|
| `create_presentation` | Create a new `.key` file with optional theme |
| `add_slide` | Append or insert a slide at a position |
| `set_slide_content` | Set title and/or body text on a slide |
| `add_text_box` | Add a free-floating text box to a slide |
| `add_image` | Add an image file to a slide |
| `add_3d_object` | Insert a USDZ/USDA/USDC 3D object onto a slide |
| `set_theme` | Change the presentation theme |

### Read
| Tool | Description |
|---|---|
| `get_presentation_info` | Name, slide count, theme |
| `list_slides` | All slides with index and title |
| `get_slide_content` | Title, body, and presenter notes for one slide |

### Run & Export
| Tool | Description |
|---|---|
| `open_presentation` | Open a `.key` file in Keynote |
| `start_slideshow` | Start the slideshow |
| `stop_slideshow` | Stop the slideshow |
| `export_presentation` | Export to PDF, PowerPoint, HTML, or QuickTime |

---

## Example Prompts

### Create a pitch deck from scratch
```
Create a 6-slide pitch deck at ~/Desktop/pitch.key using the Black theme.
Slide 1: Title "AVELA AI", subtitle "On-device intelligence for Apple platforms"
Slide 2: Title "The Problem", body "Current AI requires cloud — slow, expensive, private data exposed"
Slide 3: Title "Our Solution", body "On-device inference with sub-100ms latency"
Slide 4: Title "Market Opportunity", body "$42B TAM by 2027"
Slide 5: Title "Team", body "Ex-Apple, Google, and OpenAI engineers"
Slide 6: Title "Ask", body "Raising $3M seed round"
Then export it to PDF at ~/Desktop/pitch.pdf
```

### Open and read an existing presentation
```
Open ~/Desktop/pitch.key and list all slides with their titles.
```

### Edit a specific slide
```
Open ~/Desktop/pitch.key, go to slide 3, and update the body text to
include three bullet points about our traction metrics.
```

### Insert a 3D object
```
Open ~/Desktop/pitch.key, go to slide 2, and insert the 3D model at ~/Desktop/product.usdz.
```

### Export to multiple formats
```
Export ~/Desktop/pitch.key as both a PDF and a PowerPoint file to ~/Desktop/.
```

---

## Troubleshooting

### `keynote-mcp` not showing in `/mcp`
- Restart Claude Code after running `claude mcp add`
- Verify the binary path is correct: `ls /opt/homebrew/bin/keynote-mcp`
- Check Claude Code logs for startup errors

### "Keynote is not running"
- Open Keynote and load a presentation before calling any tool
- Use `open_presentation` as the first tool call to open your file

### "Accessibility permission denied"
- Go to **System Settings → Privacy & Security → Accessibility**
- Make sure your terminal app is listed and toggled **on**
- If it's not listed, drag your terminal app into the list manually

### "Could not find menu item 'Insert > 3D Object'"
- The `add_3d_object` tool requires Keynote to be the frontmost app
- Make sure no other dialog is open in Keynote before calling the tool

### Build fails with PCH module cache error
This happens when the project folder is moved. Fix by clearing the build cache:
```bash
rm -rf .build
swift build -c release
```

---

## Architecture

```
Keynote-mcp/
├── Package.swift
└── Sources/KeynoteMCP/
    ├── main.swift                # stdio MCP server entry point
    ├── KeynoteBridge.swift       # AppleScript automation layer
    ├── AccessibilityBridge.swift # AX API layer for 3D object insertion
    ├── ToolDefinitions.swift     # MCP tool schemas
    └── ToolDispatcher.swift      # Routes tool calls to bridge
```

The server communicates via JSON-RPC 2.0 over stdio using the official [modelcontextprotocol/swift-sdk](https://github.com/modelcontextprotocol/swift-sdk). All AppleScript and Accessibility errors are surfaced as MCP error responses with full detail.

---

## Extending

To add a new tool:
1. Add a constant in `ToolDefinitions.swift`
2. Add the `Tool(...)` definition to `ToolDefinitions.all`
3. Add the implementation to `KeynoteBridge.swift` or `AccessibilityBridge.swift`
4. Add the dispatch `case` in `ToolDispatcher.dispatch`
