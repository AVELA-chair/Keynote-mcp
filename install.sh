#!/usr/bin/env bash
# keynote-mcp installer: build, install, grant permission, and connect every MCP client found on this Mac.
#   ./install.sh                  do everything
#   ./install.sh --dry-run        show what would change, change nothing
#   ./install.sh --uninstall      remove the connections and the binary
#   ./install.sh --client cursor  only that client (claude-code, claude-desktop, cursor, windsurf, gemini, codex, vscode, pi, hermes, openclaw, opencode, copilot)
#   ./install.sh --prefix DIR     install the binary under DIR/bin (default ~/.local)
#   ./install.sh --no-build       reuse an existing build
set -euo pipefail

NAME="keynote-mcp"
ROOT="$(cd "$(dirname "$0")" && pwd)"
PKG="$ROOT/Keynote-mcp"
PREFIX="$HOME/.local"; DRY=0; UNINSTALL=0; BUILD=1; ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;; --uninstall) UNINSTALL=1 ;; --no-build) BUILD=0 ;;
    --prefix) PREFIX="$2"; shift ;; --client) ONLY="$2"; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)"; exit 2 ;;
  esac; shift
done
BIN="$PREFIX/bin/$NAME"

say()  { printf '\033[1m%s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
skip() { printf '  \033[33m-\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; }
run()  { if [ $DRY -eq 1 ]; then printf '  [dry-run] %s\n' "$*"; else "$@"; fi; }
want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }

[ "$(uname)" = "Darwin" ] || { bad "keynote-mcp needs macOS (it controls Keynote)."; exit 1; }

# Edit a JSON config that holds a map of servers (default key "mcpServers"). Adds or removes our entry,
# keeps everything else, backs up first. Optional 3rd/4th args: map key and the entry as JSON.
json_edit() { # file action(add|remove) [key] [entry-json]
  python3 - "$1" "$2" "$BIN" "$NAME" "$DRY" "${3:-mcpServers}" "${4:-}" <<'PY'
import json, os, shutil, sys, time
path, action, binp, name, dry, key, entry = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5] == "1", sys.argv[6], sys.argv[7]
entry = json.loads(entry) if entry else {"command": binp, "args": []}
data = {}
if os.path.exists(path):
    try: data = json.load(open(path))
    except Exception as e: print(f"  ✗ {path} is not valid JSON ({e}); left untouched. Add it by hand: see docs/CONNECT.md"); sys.exit(1)
servers = data.setdefault(key, {})
if action == "add":
    if servers.get(name) == entry: print("  - already connected"); sys.exit(0)
    servers[name] = entry
else:
    if name not in servers: print("  - not connected"); sys.exit(0)
    del servers[name]
if dry: print(f"  [dry-run] would {action} {name} in {path}"); sys.exit(0)
os.makedirs(os.path.dirname(path), exist_ok=True)
if os.path.exists(path): shutil.copy(path, f"{path}.bak.{int(time.time())}")
json.dump(data, open(path, "w"), indent=2)
print(f"  ✓ {'connected' if action == 'add' else 'disconnected'}: {path}")
PY
}

# Hermes keeps MCP servers in YAML (~/.hermes/config.yaml, key mcp_servers). Edit as text, no YAML library needed.
yaml_edit() { # add|remove
  local f="$HOME/.hermes/config.yaml"
  if [ "$1" = add ]; then
    if [ -f "$f" ] && grep -q "^  $NAME:" "$f"; then skip "Hermes: already connected"; return; fi
    if [ -f "$f" ] && grep -Eq "^mcp_servers:[[:space:]]*(\{\}|\[\])" "$f"; then bad "Hermes: mcp_servers is written inline in $f. Add the entry by hand (docs/CONNECT.md)"; return; fi
    if [ $DRY -eq 1 ]; then echo "  [dry-run] would add $NAME under mcp_servers in $f"; return; fi
    mkdir -p "$(dirname "$f")"; [ -f "$f" ] && cp "$f" "$f.bak.$(date +%s)"
    python3 - "$f" "$NAME" "$BIN" <<'PY'
import os, re, sys
p, name, binp = sys.argv[1:4]
block = f"  {name}:\n    command: \"{binp}\"\n    args: []\n"
s = open(p).read() if os.path.exists(p) else ""
if re.search(r"^mcp_servers:\s*$", s, re.M):
    s = re.sub(r"^(mcp_servers:\s*\n)", lambda m: m.group(1) + block, s, count=1, flags=re.M)
else:
    s = s.rstrip("\n") + ("\n\n" if s.strip() else "") + "mcp_servers:\n" + block
open(p, "w").write(s)
PY
    ok "Hermes: connected ($f). In a running chat use /reload-mcp"
  else
    [ -f "$f" ] && grep -q "^  $NAME:" "$f" || { skip "Hermes: not connected"; return; }
    if [ $DRY -eq 1 ]; then echo "  [dry-run] would remove $NAME from $f"; return; fi
    cp "$f" "$f.bak.$(date +%s)"
    python3 - "$f" "$NAME" <<'PY'
import re, sys
p, n = sys.argv[1:3]
s = open(p).read()
s = re.sub(r"^  %s:\n(?:    .*\n)+" % re.escape(n), "", s, flags=re.M)
open(p, "w").write(s)
PY
    ok "Hermes: disconnected"
  fi
}

toml_edit() { # codex config.toml
  local f="$HOME/.codex/config.toml"
  if [ "$1" = add ]; then
    if [ -f "$f" ] && grep -q "^\[mcp_servers.$NAME\]" "$f"; then skip "Codex: already connected"; return; fi
    if [ $DRY -eq 1 ]; then echo "  [dry-run] would append [mcp_servers.$NAME] to $f"; return; fi
    mkdir -p "$(dirname "$f")"; [ -f "$f" ] && cp "$f" "$f.bak.$(date +%s)"
    printf '\n[mcp_servers.%s]\ncommand = "%s"\nargs = []\n' "$NAME" "$BIN" >> "$f"; ok "Codex: connected ($f)"
  else
    [ -f "$f" ] && grep -q "^\[mcp_servers.$NAME\]" "$f" || { skip "Codex: not connected"; return; }
    if [ $DRY -eq 1 ]; then echo "  [dry-run] would remove [mcp_servers.$NAME] from $f"; return; fi
    cp "$f" "$f.bak.$(date +%s)"
    python3 - "$f" "$NAME" <<'PY'
import re, sys
p, n = sys.argv[1], sys.argv[2]
s = open(p).read()
s = re.sub(r"\n?\[mcp_servers\.%s\]\n(?:(?!\[).*\n?)*" % re.escape(n), "\n", s)
open(p, "w").write(s)
PY
    ok "Codex: disconnected"
  fi
}

connect_all() { # action
  local a="$1" found=0
  say "$([ "$a" = add ] && echo Connecting || echo Disconnecting) AI clients"
  if want claude-code && command -v claude >/dev/null 2>&1; then found=1
    if [ $DRY -eq 1 ]; then echo "  [dry-run] claude mcp $([ "$a" = add ] && echo "add --scope user $NAME -- $BIN" || echo "remove --scope user $NAME")"
    elif [ "$a" = add ]; then claude mcp remove --scope user "$NAME" >/dev/null 2>&1 || true
      claude mcp add --scope user "$NAME" -- "$BIN" >/dev/null 2>&1 && ok "Claude Code (all projects)" || bad "Claude Code: registration failed (run: claude mcp add --scope user $NAME -- $BIN)"
    else claude mcp remove --scope user "$NAME" >/dev/null 2>&1 && ok "Claude Code" || skip "Claude Code: not connected"; fi
  fi
  if want claude-desktop && [ -d "$HOME/Library/Application Support/Claude" ]; then found=1; echo "Claude Desktop"; json_edit "$HOME/Library/Application Support/Claude/claude_desktop_config.json" "$a"; fi
  if want cursor && [ -d "$HOME/.cursor" ]; then found=1; echo "Cursor"; json_edit "$HOME/.cursor/mcp.json" "$a"; fi
  if want windsurf && [ -d "$HOME/.codeium/windsurf" ]; then found=1; echo "Windsurf"; json_edit "$HOME/.codeium/windsurf/mcp_config.json" "$a"; fi
  if want gemini && [ -d "$HOME/.gemini" ]; then found=1; echo "Gemini CLI"; json_edit "$HOME/.gemini/settings.json" "$a"; fi
  if want codex && [ -d "$HOME/.codex" ]; then found=1; toml_edit "$a"; fi
  if want pi && { command -v pi >/dev/null 2>&1 || [ -d "$HOME/.pi" ]; }; then found=1; echo "Pi"
    pv=""; command -v pi >/dev/null 2>&1 && pv="$(pi --version 2>/dev/null | head -1 | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
    # Pi 0.99+ has MCP built in. Older Pi would treat "mcp" as a chat message, so only read its version, never probe.
    if [ -n "$pv" ] && [ "$(printf '%s\n0.99.0\n' "$pv" | sort -V | head -1)" = "0.99.0" ]; then
      if [ $DRY -eq 1 ]; then echo "  [dry-run] pi mcp $([ "$a" = add ] && echo "add $NAME -- $BIN" || echo "remove $NAME")"
      elif [ "$a" = add ]; then pi mcp remove "$NAME" >/dev/null 2>&1 || true; pi mcp add "$NAME" -- "$BIN" >/dev/null 2>&1 && ok "Pi (built-in MCP)" || bad "Pi: run  pi mcp add $NAME -- $BIN"
      else pi mcp remove "$NAME" >/dev/null 2>&1 && ok "Pi" || skip "Pi: not connected"; fi
    else
      json_edit "$HOME/.pi/agent/mcp.json" "$a"
      [ "$a" = add ] && skip "This Pi has no built-in MCP. Install the adapter once:  pi install npm:pi-mcp-adapter   (then /reload in Pi)"
    fi
  fi
  if want hermes && [ -d "$HOME/.hermes" ]; then found=1; echo "Hermes"; yaml_edit "$a"; fi
  if want openclaw && command -v openclaw >/dev/null 2>&1; then found=1; echo "OpenClaw"
    if [ $DRY -eq 1 ]; then echo "  [dry-run] openclaw mcp $([ "$a" = add ] && echo "set $NAME <json>" || echo "unset $NAME")"
    elif [ "$a" = add ]; then openclaw mcp set "$NAME" "{\"command\":\"$BIN\",\"args\":[]}" >/dev/null 2>&1 && ok "OpenClaw" || bad "OpenClaw: run  openclaw mcp set $NAME '{\"command\":\"$BIN\",\"args\":[]}'"
    else openclaw mcp unset "$NAME" >/dev/null 2>&1 && ok "OpenClaw: disconnected" || skip "OpenClaw: not connected (or remove it in Settings > MCP)"; fi
  fi
  if want opencode && { command -v opencode >/dev/null 2>&1 || [ -d "$HOME/.config/opencode" ]; }; then found=1; echo "OpenCode"
    json_edit "$HOME/.config/opencode/opencode.json" "$a" mcp "{\"type\":\"local\",\"command\":[\"$BIN\"],\"enabled\":true}"; fi
  if want copilot && [ -d "$HOME/.copilot" ]; then found=1; echo "GitHub Copilot CLI"
    json_edit "$HOME/.copilot/mcp-config.json" "$a" mcpServers "{\"type\":\"local\",\"command\":\"$BIN\",\"args\":[],\"tools\":[\"*\"]}"; fi
  if want vscode && command -v code >/dev/null 2>&1 && [ "$a" = add ]; then found=1
    if [ $DRY -eq 1 ]; then echo "  [dry-run] code --add-mcp ($NAME)"
    else code --add-mcp "{\"name\":\"$NAME\",\"command\":\"$BIN\",\"args\":[]}" >/dev/null 2>&1 && ok "VS Code" || skip "VS Code: could not register (add it from the MCP view)"; fi
  fi
  [ $found -eq 1 ] || skip "No supported agent found. Any MCP agent works: see docs/CONNECT.md, or run  $BIN --print-config  and paste it into the agent's MCP settings."
  [ "$a" = add ] && echo "  Not auto-detected (Zed, Goose, Cline, Amp, others): follow docs/CONNECT.md" || true
}

if [ $UNINSTALL -eq 1 ]; then
  connect_all remove
  say "Removing binary"; if [ -e "$BIN" ]; then run rm -f "$BIN"; ok "$BIN"; else skip "not installed"; fi
  exit 0
fi

say "1/4  Checking tools"
if ! command -v swift >/dev/null 2>&1; then
  bad "Swift not found. Run:  xcode-select --install   then run ./install.sh again."; exit 1
fi
ok "Swift $(swift --version 2>&1 | head -1 | sed 's/.*version \([0-9.]*\).*/\1/')"
if [ -d "/Applications/Keynote.app" ] || [ -d "/Applications/Keynote Creator Studio.app" ]; then ok "Keynote found"; else bad "Keynote is not installed (free in the Mac App Store). Continuing, but nothing will work until it is."; fi

say "2/4  Building"
if [ $BUILD -eq 1 ]; then
  if [ $DRY -eq 1 ]; then echo "  [dry-run] swift build -c release (in $PKG)"; else (cd "$PKG" && swift build -c release 2>&1 | tail -3); fi
fi
if [ $DRY -eq 0 ] && [ ! -x "$PKG/.build/release/$NAME" ]; then bad "Build failed: $PKG/.build/release/$NAME is missing."; exit 1; fi

say "3/4  Installing to $BIN"
run mkdir -p "$PREFIX/bin"
run cp "$PKG/.build/release/$NAME" "$BIN"
[ $DRY -eq 1 ] || { xattr -d com.apple.quarantine "$BIN" 2>/dev/null || true; ok "installed"; }
case ":$PATH:" in *":$PREFIX/bin:"*) ;; *) skip "Add $PREFIX/bin to your PATH to run '$NAME' yourself (not needed for MCP clients)." ;; esac

connect_all add

say "4/4  Permissions"
if [ $DRY -eq 1 ]; then echo "  [dry-run] $BIN --setup"; else "$BIN" --setup | sed -n '3,9p'; fi

echo
say "Done. Restart your AI client, then try:  \"Use keynote-mcp to design a 6-slide deck about <anything>\""
echo "Diagnose anytime:  $BIN --doctor      Remove:  ./install.sh --uninstall"
