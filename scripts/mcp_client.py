#!/usr/bin/env python3
"""Tiny MCP stdio client for testing keynote-mcp.
Usage: mcp_client.py [--bin PATH] init | rpc METHOD [JSON]
       mcp_client.py [--bin PATH] call TOOL '{"json":"args"}' [TOOL '{...}' ...]
       mcp_client.py [--bin PATH] list
"""
import json, os, subprocess, sys

def main():
    a = sys.argv[1:]
    binp = os.path.join(os.path.dirname(__file__), "..", "Keynote-mcp", ".build", "release", "keynote-mcp")
    if a[:1] == ["--bin"]:
        binp, a = a[1], a[2:]
    p = subprocess.Popen([binp], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    n = 0
    def rpc(method, params=None, notify=False):
        nonlocal n
        msg = {"jsonrpc": "2.0", "method": method}
        if params is not None: msg["params"] = params
        if not notify:
            n += 1; msg["id"] = n
        p.stdin.write(json.dumps(msg) + "\n"); p.stdin.flush()
        if notify: return None
        while True:
            line = p.stdout.readline()
            if not line: raise SystemExit("server closed")
            r = json.loads(line)
            if r.get("id") == n: return r
    init = rpc("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}})
    rpc("notifications/initialized", notify=True)
    failed = 0
    if a[0] == "init":
        r = init["result"]; print(json.dumps({"server": r.get("serverInfo"), "capabilities": r.get("capabilities"), "instructions": (r.get("instructions") or "")[:200] + "..."}, indent=1))
    elif a[0] == "rpc":
        print(json.dumps(rpc(a[1], json.loads(a[2] if len(a) > 2 else "{}")), indent=1)[:1500])
    elif a[0] == "list":
        tools = rpc("tools/list")["result"]["tools"]
        print(len(tools), "tools"); [print(t["name"]) for t in tools]
    else:
        pairs = a[1:]
        for i in range(0, len(pairs), 2):
            r = rpc("tools/call", {"name": pairs[i], "arguments": json.loads(pairs[i + 1])})
            res = r.get("result") or {}
            text = "".join(c.get("text", "") for c in res.get("content", [])) or json.dumps(r.get("error"))
            bad = res.get("isError") or "error" in r
            failed += bool(bad)
            print(("FAIL " if bad else "ok   ") + pairs[i] + ": " + text[:600])
    p.stdin.close(); p.terminate()
    sys.exit(1 if failed else 0)
main()
