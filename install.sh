#!/usr/bin/env bash
# keynote-mcp installer: build, install, grant permission, and connect every MCP client found on this Mac.
#   ./install.sh                  do everything
#   ./install.sh --dry-run        show what would change, change nothing
#   ./install.sh --uninstall      remove the connections and the binary
#   ./install.sh --client cursor  only that client (claude-code, claude-desktop, cursor, windsurf, gemini, codex, vscode)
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

# Edit a JSON config that has an "mcpServers" map. Adds or removes our entry, keeps everything else, backs up first.
json_edit() { # file action(add|remove)
  python3 - "$1" "$2" "$BIN" "$NAME" "$DRY" <<'PY'
import json, os, shutil, sys, time
path, action, binp, name, dry = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5] == "1"
data = {}
if os.path.exists(path):
    try: data = json.load(open(path))
    except Exception as e: print(f"  ✗ {path} is not valid JSON ({e}); left untouched"); sys.exit(1)
servers = data.setdefault("mcpServers", {})
if action == "add":
    if servers.get(name, {}).get("command") == binp: print("  - already connected"); sys.exit(0)
    servers[name] = {"command": binp, "args": []}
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
  if want vscode && command -v code >/dev/null 2>&1 && [ "$a" = add ]; then found=1
    if [ $DRY -eq 1 ]; then echo "  [dry-run] code --add-mcp ($NAME)"
    else code --add-mcp "{\"name\":\"$NAME\",\"command\":\"$BIN\",\"args\":[]}" >/dev/null 2>&1 && ok "VS Code" || skip "VS Code: could not register (add it from the MCP view)"; fi
  fi
  [ $found -eq 1 ] || skip "No supported client found. Any MCP client works: run  $BIN --print-config  and paste it into the client's MCP settings."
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
