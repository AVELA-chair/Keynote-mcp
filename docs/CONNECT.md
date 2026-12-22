# Connect keynote-mcp to your agent

keynote-mcp is a standard MCP server that talks over **stdio**: an agent starts it as a command and speaks MCP through its standard input and output. Every agent needs the same two facts:

- **command:** the path to the binary, `~/.local/bin/keynote-mcp` after `./install.sh` (or `Keynote-mcp/.build/release/keynote-mcp` if you only ran `swift build -c release`)
- **arguments:** none

Fastest route for all of the agents below that are marked "auto": `./install.sh`. It finds them and connects each. `./install.sh --client pi` connects just one. `./install.sh --dry-run` shows what it would change. `./install.sh --uninstall` removes everything. Restart the agent afterwards.

Check any connection with `keynote-mcp --doctor`, then ask the agent: *"List my open Keynote presentations."*

| Agent | Installer | Command or file |
|---|---|---|
| **Claude Code** | auto | `claude mcp add --scope user keynote-mcp -- ~/.local/bin/keynote-mcp`, then restart and run `/mcp` |
| **Claude Desktop** | auto | `~/Library/Application Support/Claude/claude_desktop_config.json`, key `mcpServers` |
| **Codex CLI** | auto | `~/.codex/config.toml`, table `[mcp_servers.keynote-mcp]` |
| **Gemini CLI** | auto | `~/.gemini/settings.json`, key `mcpServers` |
| **Cursor** | auto | `~/.cursor/mcp.json`, key `mcpServers` |
| **Windsurf** | auto | `~/.codeium/windsurf/mcp_config.json`, key `mcpServers` |
| **VS Code / Copilot Chat** | auto | `code --add-mcp '{"name":"keynote-mcp","command":"<path>","args":[]}'` |
| **GitHub Copilot CLI** | auto | `~/.copilot/mcp-config.json`, key `mcpServers` (entry also has `"type":"local"`, `"tools":["*"]`) |
| **Pi** | auto | Pi 0.99+: `pi mcp add keynote-mcp -- <path>`. Older Pi: add the adapter once with `pi install npm:pi-mcp-adapter`; the installer writes `~/.pi/agent/mcp.json`, then `/reload` in Pi |
| **Hermes Agent** | auto | `~/.hermes/config.yaml`, key `mcp_servers`. In a running chat use `/reload-mcp` |
| **OpenClaw** | auto | `openclaw mcp set keynote-mcp '{"command":"<path>","args":[]}'`, check with `openclaw mcp probe keynote-mcp` |
| **OpenCode** | auto | `~/.config/opencode/opencode.json`, key `mcp`, entry `{"type":"local","command":["<path>"],"enabled":true}` |
| **Zed** | manual | `settings.json`, key `context_servers`: `{"keynote-mcp": {"command": {"path": "<path>", "args": []}}}` |
| **Goose** | manual | `goose configure` > Add Extension > Command-line Extension, command `<path>` |
| **Cline** | manual | MCP Servers panel > Configure, add to `cline_mcp_settings.json` under `mcpServers` (snippet below) |
| **Any other MCP agent** | manual | Add a stdio server with the command above and no arguments |

## The generic snippet

`keynote-mcp --print-config` prints this with your real path filled in:

```json
{
  "mcpServers": {
    "keynote-mcp": { "command": "/Users/you/.local/bin/keynote-mcp", "args": [] }
  }
}
```

## Choosing a Keynote

If both Keynote and Keynote Creator Studio are installed, keynote-mcp drives the free Keynote. To change that, set an environment variable in the agent's server entry, for example `"env": {"KEYNOTE_MCP_APP": "creator"}`.

## macOS permissions

The first time an agent uses the server, macOS asks whether it may control Keynote. Click **OK**. If you missed it: System Settings > Privacy & Security > **Automation**, and allow your agent (or terminal) to control Keynote. `add_image`, `insert_shape` and other menu-driven tools also need **Accessibility** for the same app.

## How well each is verified

- **Tested end to end here:** the server itself, over the MCP protocol, with Keynote 14.2 and Keynote Creator Studio 16.
- **Config edits tested (in a throwaway home folder, not inside the agent):** Claude Code, Claude Desktop, Cursor, Gemini CLI, Codex, Windsurf, Pi, Hermes, OpenCode, Copilot CLI. Formats come from each agent's own documentation.
- **Not tested at all:** OpenClaw, Zed, Goose and Cline (not installed here). If a format has changed in your version, use `keynote-mcp --print-config` and that agent's own MCP instructions, then open an issue so the installer can be fixed.
- **Pi note:** the Pi installed on the author's Mac (0.60) has no built-in MCP, so it needs the adapter extension above.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Agent doesn't list the tools | Restart the agent. Check the path in its config exists and runs: `keynote-mcp --version` |
| "macOS blocked control of Keynote" | Grant Automation permission (see above) |
| Wrong Keynote opens | Set `KEYNOTE_MCP_APP` |
| Anything else | `keynote-mcp --doctor`, and `KEYNOTE_MCP_DEBUG=1` saves the last script to `/tmp/keynote-mcp-last.applescript` |
