#!/usr/bin/env bash
# Smoke test for keynote-mcp. Needs Keynote and the Automation permission. Run: scripts/smoke_test.sh
set -u
cd "$(dirname "$0")/.."
T="$(mktemp -d /private/tmp/keynote-mcp-smoke.XXXXXX)"
K="$T/smoke.key"
IMG="${SMOKE_IMAGE:-/System/Library/Desktop Pictures/Solid Colors/Blue Violet.png}"
fail=0
step() { out=$(python3 scripts/mcp_client.py call "$@" 2>&1); rc=$?; echo "$out" | head -${LINES_SHOWN:-2} | cut -c1-${CUT:-200}; [ $rc -ne 0 ] && fail=1; }
j() { python3 -c 'import json,sys; print(json.dumps(dict(a.split("=",1) for a in sys.argv[1:])))' "$@"; }

step doctor '{}'
step create_presentation "{\"title\":\"Smoke \\\"test\\\"\",\"output_path\":\"$K\"}"
step add_slide "{\"document_path\":\"$K\"}"
step set_slide_content "{\"document_path\":\"$K\",\"slide_index\":1,\"title\":\"Quote \\\" and \\\\ and \$HOME\",\"body\":\"line1\\nline2\"}"
step add_text_box "{\"document_path\":\"$K\",\"slide_index\":2,\"text\":\"Hello \\\"world\\\"\\nsecond line\",\"x\":100,\"y\":100,\"width\":600,\"height\":120}"
[ -f "$IMG" ] && step add_image "{\"document_path\":\"$K\",\"slide_index\":2,\"image_path\":\"$IMG\",\"x\":200,\"y\":300,\"width\":400,\"height\":300}"
step set_presenter_notes "{\"document_path\":\"$K\",\"slide_index\":1,\"notes\":\"Notes \\\"quoted\\\"\\nnext line\"}"
step set_slide_transition "{\"document_path\":\"$K\",\"slide_index\":1,\"effect\":\"dissolve\",\"duration\":0.5}"
step duplicate_slide "{\"document_path\":\"$K\",\"slide_index\":1}"
step delete_slide "{\"document_path\":\"$K\",\"slide_index\":3}"
LINES_SHOWN=12 step get_all_slides "{\"document_path\":\"$K\"}"
step export_pdf "{\"document_path\":\"$K\",\"export_path\":\"$T/out.pdf\"}"
step export_images "{\"document_path\":\"$K\",\"export_path\":\"$T/imgs\"}"
step save_presentation "{\"document_path\":\"$K\"}"
# rejects bad input instead of running it
out=$(python3 scripts/mcp_client.py call export_presentation "{\"document_path\":\"$K\",\"export_path\":\"$T/x\",\"format\":\"PDF\\\" & (do shell script \\\"touch $T/pwned\\\") & \\\"\"}" 2>&1)
if [ -e "$T/pwned" ]; then echo "FAIL: injection executed"; fail=1; else echo "ok   injection blocked"; fi
step lint_deck '{"spec":{"slides":[{"layout":{"dir":"v"},"elements":[{"text":"Hi","size":"title"}]}]}}'
step build_deck "{\"spec\":{\"theme\":{\"preset\":\"paper\"},\"slides\":[{\"notes\":\"n\",\"layout\":{\"dir\":\"v\"},\"elements\":[{\"text\":\"Smoke\",\"size\":\"display\"}]}]},\"output_path\":\"$T/built.key\",\"keep_open\":false}"
# layouts
step list_layouts "{\"document_path\":\"$K\"}"
step set_slide_layout "{\"document_path\":\"$K\",\"slide_index\":1,\"layout\":\"Blank\"}"
# video (needs a .mov/.mp4: set SMOKE_VIDEO, or a clip next to the ads is used when present)
VID="${SMOKE_VIDEO:-}"; [ -z "$VID" ] && VID="$(ls "$HOME"/Downloads/*/Ads/*.mp4 2>/dev/null | head -1)"
if [ -n "$VID" ] && [ -f "$VID" ]; then
  step add_video "{\"document_path\":\"$K\",\"slide_index\":1,\"video_path\":\"$VID\",\"x\":100,\"y\":100,\"width\":640,\"height\":360,\"loop\":true}"
else echo "skip add_video (set SMOKE_VIDEO=/path/clip.mp4)"; fi
# animated GIF stays animated: build a 3-frame gif, build a deck with it, count frames inside the .key
if python3 -c "import PIL" 2>/dev/null; then
  python3 -c "
from PIL import Image
f=[Image.new('RGB',(60,40),c) for c in [(255,0,0),(0,255,0),(0,0,255)]]
f[0].save('$T/a.gif',save_all=True,append_images=f[1:],duration=200,loop=0)"
  step build_deck "{\"spec\":{\"slides\":[{\"layout\":{\"dir\":\"v\",\"padding\":96},\"elements\":[{\"image\":\"$T/a.gif\",\"w\":600,\"h\":400}]}]},\"output_path\":\"$T/gif.key\",\"keep_open\":false}"
  mkdir -p "$T/gx" && unzip -q -o "$T/gif.key" -d "$T/gx" 2>/dev/null
  if [ -n "$(ls "$T"/gx/Data/*.gif 2>/dev/null)" ]; then echo "ok   animated gif kept in deck"; else echo "FAIL: gif was flattened"; fail=1; fi
else echo "skip gif check (needs Pillow: pip install pillow)"; fi
# failures leave nothing open
# animations written by build_deck must survive the Keynote import, with order, timing and grouping
cat > "$T/anim.json" <<JSON
{"output_path":"$T/anim.key","keep_open":false,"spec":{"slides":[{"children":[
 {"type":"text","text":"Title","x":100,"y":60,"w":900,"h":100,"anim":"appear"},
 {"type":"stack","fill":"#EEF3FF","padding":24,"x":100,"y":200,"w":500,"h":200,"anim":{"effect":"fade","duration":1},"children":[{"type":"text","text":"Card"},{"type":"text","text":"Body"}]},
 {"type":"shape","shape":"circle","fill":"#FF3B30","x":700,"y":200,"w":150,"h":150,"anim":{"effect":"wipe","on":"with"}},
 {"type":"text","text":"Late","x":100,"y":500,"w":600,"h":80,"anim":{"effect":"zoom","on":"after","delay":0.5}}]}]}}
JSON
out=$(python3 scripts/mcp_client.py call build_deck "$(cat "$T/anim.json")" 2>&1)
echo "$out" | grep -q "^FAIL" && { echo "$out" | head -2 | cut -c1-200; fail=1; }
out=$(python3 scripts/mcp_client.py call list_animations "{\"document_path\":\"$T/anim.key\"}" 2>&1)
if echo "$out" | grep -q "4 build animation" && echo "$out" | grep -q "with previous" && echo "$out" | grep -q "after previous, 0.5s, delay 0.5s"; then echo "ok   build_deck animations kept (4 builds, with/after/delay)"; else echo "FAIL animations: $out" | head -6; fail=1; fi
# paragraph-by-paragraph text build: one step per paragraph, later ones automatic
cat > "$T/para.json" <<JSON
{"output_path":"$T/para.key","keep_open":false,"spec":{"slides":[{"children":[
 {"type":"text","text":"One\nTwo\nThree","x":100,"y":100,"w":800,"h":240,"anim":{"effect":"fly","by":"paragraph","each":"after"}}]}]}}
JSON
python3 scripts/mcp_client.py call build_deck "$(cat "$T/para.json")" >/dev/null 2>&1
out=$(python3 scripts/mcp_client.py call list_animations "{\"document_path\":\"$T/para.key\"}" 2>&1)
if echo "$out" | grep -q "3 build animation" && [ "$(echo "$out" | grep -c 'by paragraph')" = 3 ] && [ "$(echo "$out" | grep -c 'after previous')" = 2 ]; then echo "ok   paragraph builds kept (3 steps, 2 automatic)"; else echo "FAIL paragraph builds: $out" | head -6; fail=1; fi
mkdir -p "$T/ro" && chmod 555 "$T/ro"
out=$(python3 scripts/mcp_client.py call build_deck "{\"spec\":{\"slides\":[{\"elements\":[{\"text\":\"x\"}]}]},\"output_path\":\"$T/ro/x.key\"}" 2>&1)
chmod 755 "$T/ro"
echo "$out" | grep -q "not writable" && echo "ok   unwritable folder refused up front" || { echo "FAIL: $out" | head -2; fail=1; }
echo "x" > "$T/bad.pptx"
out=$(python3 scripts/mcp_client.py call convert_to_keynote "{\"input_path\":\"$T/bad.pptx\",\"output_path\":\"$T/bad.key\"}" 2>&1)
echo "$out" | grep -q "not a valid .pptx\|Not a valid .pptx" && echo "ok   bad pptx explained" || { echo "FAIL: $out" | head -2; fail=1; }
left=$(python3 scripts/mcp_client.py call list_presentations '{}' 2>&1 | grep -c "kmcp-")
[ "$left" = "0" ] && echo "ok   no leftover import documents" || { echo "FAIL: $left leftover kmcp- documents"; fail=1; }
step close_presentation "{\"document_path\":\"$K\"}"
rm -rf "$T"
[ $fail -eq 0 ] && echo "ALL OK" || { echo "SOME FAILED"; exit 1; }
