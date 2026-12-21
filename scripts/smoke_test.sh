#!/usr/bin/env bash
# Smoke test for keynote-mcp. Needs Keynote and the Automation permission. Run: scripts/smoke_test.sh
set -u
cd "$(dirname "$0")/.."
T="$(mktemp -d /private/tmp/keynote-mcp-smoke.XXXXXX)"
K="$T/smoke.key"
IMG="${SMOKE_IMAGE:-/System/Library/Desktop Pictures/Solid Colors/Blue Violet.png}"
fail=0
step() { out=$(python3 scripts/mcp_client.py call "$@" 2>&1); rc=$?; echo "$out" | head -${LINES_SHOWN:-2} | cut -c1-200; [ $rc -ne 0 ] && fail=1; }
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
step close_presentation "{\"document_path\":\"$K\"}"
rm -rf "$T"
[ $fail -eq 0 ] && echo "ALL OK" || { echo "SOME FAILED"; exit 1; }
