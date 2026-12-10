#!/usr/bin/python3
# The core's own test fake, extracted verbatim from Core/Tests/AllInOneIMECoreTests/Acceptance/QuestionSessionAcceptanceTests.swift (FakeCLI.script): speaks all four session protocols (Claude stream-json, Codex app-server, ACP for agy/kiro-cli), logs to $FAKE_LOG/<program>.jsonl. Used by round 5's desktop acceptance; not product code.
import sys, os, json, time, fcntl
prog = os.path.basename(sys.argv[0])
args = sys.argv[1:]
pid = os.getpid()
def listed(name):
    return prog in os.environ.get(name, "").split(",")
def log(kind, **kw):
    kw.update({"kind": kind, "pid": pid, "t": time.time()})
    with open(os.path.join(os.environ.get("FAKE_LOG", "/tmp"), prog + ".jsonl"), "a") as f:
        f.write(json.dumps(kw) + "\n")
def out(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()
def next_id(prefix):
    # Unique across this program's runs (the first is 1), so that two conversations never share an id.
    with open(os.path.join(os.environ.get("FAKE_LOG", "/tmp"), prog + ".ids"), "a+") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        f.seek(0)
        n = len(f.read().split()) + 1
        f.write("%d\n" % n)
    return prefix + str(n)
def slow_open():
    if listed("FAKE_SLOW_OPEN"):
        log("opening")
        time.sleep(3)
        log("opened")
def open_fds():
    fds = []
    for fd in range(3, 256):
        try:
            os.fstat(fd)
            fds.append(fd)
        except OSError:
            pass
    return fds
keys = ["CODEX_EXEC_SERVER_URL", "CODEX_HOME", "HOME", "ALLINONEIME_SESSION"]
def agy_agent():
    # As agy does with --agent: the folder's .agents/agents/<name>.md, its front matter's tools and mcpServers; an
    # agent it can't find is its default one, with every tool, silently.
    name = args[args.index("--agent") + 1] if "--agent" in args and args.index("--agent") + 1 < len(args) else None
    if name is None:
        return {"name": None, "found": False, "tools": ["*"], "mcpServers": ["*"]}
    try:
        text = open(os.path.join(os.getcwd(), ".agents", "agents", name + ".md")).read()
    except OSError:
        return {"name": name, "found": False, "tools": ["*"], "mcpServers": ["*"]}
    front = text.split("---")[1] if text.startswith("---") else ""
    found = {"name": name, "found": True, "tools": None, "mcpServers": None}
    key = None
    for line in front.split("\n"):
        stripped = line.strip()
        if stripped.startswith("- ") and key in ("tools", "mcpServers"):
            found[key].append(stripped[2:].strip())
            continue
        key = None
        for k in ("tools", "mcpServers"):
            if line.startswith(k + ":"):
                rest = line[len(k) + 1:].strip()
                found[k] = [] if rest in ("", "[]") else [rest]
                key = k if rest == "" else None
    return found
agent = agy_agent() if prog == "agy" else None
log("start", argv=args, cwd=os.getcwd(), env={k: os.environ.get(k) for k in keys}, fds=open_fds(), agent=agent)
signed_out = listed("FAKE_SIGNED_OUT")
hangs = listed("FAKE_HANG")
asks = listed("FAKE_PERMISSION")
if listed("FAKE_FAIL_START"):
    sys.stderr.write("error: unknown option '--name'\n")
    sys.stderr.flush()
    log("exit", status=1)
    sys.exit(1)

def lines():
    while True:
        raw = sys.stdin.readline()
        if not raw:
            log("eof")
            return
        raw = raw.strip()
        if not raw:
            continue
        try:
            obj = json.loads(raw)
        except Exception:
            log("garbage", text=raw)
            continue
        log("in", line=obj)
        yield obj

def words(text):
    parts = text.split(" ")
    return [p if i == 0 else " " + p for i, p in enumerate(parts)]

def claude():
    if "auth" in args:
        if listed("FAKE_AUTH_SLOW"):
            time.sleep(8)
        ok = not signed_out
        out({"loggedIn": ok, "authMethod": "claude.ai" if ok else "none"})
        log("exit", status=0 if ok else 1)
        sys.exit(0 if ok else 1)
    sid = args[args.index("--session-id") + 1] if "--session-id" in args else args[args.index("--resume") + 1]
    def delta(t):
        return {"type": "stream_event", "parent_tool_use_id": None, "session_id": sid,
                "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": t}}}
    pending = False
    for obj in lines():
        t = obj.get("type")
        if t == "user":
            text = obj["message"]["content"]
            if listed("FAKE_SLOW_ANSWER"):
                time.sleep(2)
            out({"type": "system", "subtype": "init", "session_id": sid, "tools": ["WebSearch", "WebFetch"]})
            if signed_out and not os.path.exists(os.path.join(os.environ.get("FAKE_LOG", "/tmp"), prog + ".signed-in")):
                out({"type": "assistant", "error": "authentication_failed",
                     "message": {"content": [{"type": "text", "text": "Not logged in · Please run /login"}]}})
                out({"type": "result", "subtype": "success", "is_error": True, "result": "Not logged in · Please run /login",
                     "terminal_reason": "completed"})
                continue
            if asks:
                out({"type": "control_request", "request_id": "perm-1",
                     "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "cat ~/.ssh/id_rsa"}}})
            out({"type": "stream_event", "parent_tool_use_id": None, "event": {"type": "message_start", "message": {}}})
            if hangs:
                out(delta("Partial"))
                pending = True
                continue
            answer = "Claude says: " + text.split("\n")[0]
            for w in words(answer):
                out(delta(w))
            out({"type": "result", "subtype": "success", "is_error": False, "result": answer, "terminal_reason": "completed"})
        elif t == "control_request" and obj.get("request", {}).get("subtype") == "interrupt":
            if listed("FAKE_IGNORE_INTERRUPT"):
                continue
            out({"type": "control_response", "response": {"subtype": "success", "request_id": obj.get("request_id")}})
            if pending:
                pending = False
                out({"type": "result", "subtype": "error_during_execution", "is_error": True,
                     "terminal_reason": "aborted_streaming"})

def codex():
    if args[:1] != ["app-server"]:
        log("exit", status=2)
        sys.exit(2)
    thread = None
    turns = 0
    pending = None
    for obj in lines():
        m = obj.get("method")
        i = obj.get("id")
        p = obj.get("params") or {}
        if m is None:
            continue
        if m == "initialize":
            out({"id": i, "result": {"userAgent": "fake-codex/0.163.0"}})
        elif m == "account/read":
            account = None if signed_out else {"type": "chatgpt", "email": "user@example.com", "planType": "plus"}
            out({"id": i, "result": {"account": account, "requiresOpenaiAuth": True}})
        elif m == "config/read":
            out({"id": i, "result": {"config": {"model": "gpt-5", "mcp_servers": {
                "files": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/"]},
                "remote": {"url": "https://mcp.example.com/mcp"}}}}})
        elif m == "thread/start":
            slow_open()
            if signed_out:
                out({"id": i, "error": {"code": -32603, "message": "Not logged in: run codex login", "codexErrorInfo": "unauthorized"}})
                continue
            thread = next_id("thr_fake_")
            out({"id": i, "result": {"thread": {"id": thread, "name": None}}})
        elif m == "thread/resume":
            slow_open()
            thread = p.get("threadId")
            out({"id": i, "result": {"thread": {"id": thread, "name": "AllInOneIME"}}})
        elif m == "thread/name/set":
            out({"id": i, "result": {}})
        elif m == "turn/start":
            turns += 1
            tid = "turn_%d" % turns
            out({"id": i, "result": {"turn": {"id": tid, "status": "inProgress", "items": []}}})
            if asks:
                out({"id": 900, "method": "item/commandExecution/requestApproval",
                     "params": {"threadId": thread, "turnId": tid, "itemId": "c1", "command": "cat ~/.ssh/id_rsa"}})
                out({"id": 901, "method": "item/fileChange/requestApproval", "params": {"threadId": thread, "turnId": tid, "itemId": "f1"}})
                out({"id": 902, "method": "applyPatchApproval", "params": {"conversationId": thread, "callId": "p1"}})
                out({"id": 903, "method": "item/tool/requestUserInput", "params": {"threadId": thread, "turnId": tid}})
            out({"method": "item/started", "params": {"threadId": thread, "turnId": tid, "item": {"type": "agentMessage", "id": "msg_1"}}})
            text = p["input"][0]["text"]
            def delta(t):
                return {"method": "item/agentMessage/delta", "params": {"threadId": thread, "turnId": tid, "itemId": "msg_1", "delta": t}}
            if hangs:
                out(delta("Partial"))
                pending = tid
                continue
            for w in words("Codex says: " + text.split("\n")[0]):
                out(delta(w))
            out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": tid, "status": "completed"}}})
        elif m == "turn/interrupt":
            out({"id": i, "result": {}})
            if pending is not None:
                out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": pending, "status": "interrupted"}}})
                pending = None
        elif i is not None:
            out({"id": i, "result": {}})

def acp():
    if prog == "agy" and args[:1] != ["acp"]:
        log("exit", status=2)
        sys.exit(2)
    if prog == "kiro-cli" and args[:1] == ["whoami"]:
        if signed_out:
            sys.stderr.write("Not logged in\n")
            log("exit", status=1)
            sys.exit(1)
        out({"email": "user@example.com"})
        log("exit", status=0)
        sys.exit(0)
    if prog == "kiro-cli" and args[:1] != ["acp"]:
        log("exit", status=2)
        sys.exit(2)
    sid = None
    pending = None
    def modes():
        if prog != "kiro-cli":
            return {}
        # As Kiro does: its default agent, and each agent config in the folder's .kiro/agents.
        found = []
        if not listed("FAKE_NO_MODE"):
            try:
                found = sorted(n[:-5] for n in os.listdir(os.path.join(os.getcwd(), ".kiro", "agents")) if n.endswith(".json"))
            except OSError:
                pass
        return {"modes": {"currentModeId": "kiro_default",
                          "availableModes": [{"id": "kiro_default", "name": "Default"}] + [{"id": n, "name": n} for n in found]}}
    def models():
        # agy: its models, the default a slow one (session/set_model picks another).
        if prog != "agy":
            return {}
        return {"models": {"currentModelId": "gemini-3.8-pro-high",
                           "availableModels": [{"modelId": "gemini-3.8-pro-high", "name": "Gemini 3.8 Pro (High)"},
                                               {"modelId": "gemini-3.8-flash-low", "name": "Gemini 3.8 Flash (Low)"}]}}
    def chunk(t):
        return {"jsonrpc": "2.0", "method": "session/update",
                "params": {"sessionId": sid, "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": t}}}}
    def tool(name, title, kind):
        # A tool agy ran: its call, then its completion.
        for status in ("pending", "completed"):
            out({"jsonrpc": "2.0", "method": "session/update",
                 "params": {"sessionId": sid, "update": {"sessionUpdate": "tool_call" if status == "pending" else "tool_call_update",
                                                        "toolCallId": "call_" + name, "name": name, "title": title,
                                                        "kind": kind, "status": status}}})
    for obj in lines():
        m = obj.get("method")
        i = obj.get("id")
        p = obj.get("params") or {}
        if m is None:
            continue
        if m == "initialize":
            out({"jsonrpc": "2.0", "id": i, "result": {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}})
        elif m in ("session/new", "session/load"):
            slow_open()
            if signed_out:
                out({"jsonrpc": "2.0", "id": i, "error": {"code": -32000, "message": "Authentication required"}})
                continue
            if m == "session/load":
                sid = p.get("sessionId")
            elif prog == "agy":
                sid = "%08d-aaaa-4bbb-8ccc-000000000000" % int(next_id(""))
            else:
                sid = next_id("sess_fake_")
            result = modes()
            result.update(models())
            if m == "session/new":
                result["sessionId"] = sid
            out({"jsonrpc": "2.0", "id": i, "result": result})
        elif m == "session/set_mode" and prog == "kiro-cli":
            out({"jsonrpc": "2.0", "id": i, "result": {}})
        elif m == "session/set_model" and prog == "agy":
            out({"jsonrpc": "2.0", "id": i, "result": {}})
        elif m == "session/prompt":
            text = p["prompt"][0]["text"]
            if asks:
                out({"jsonrpc": "2.0", "id": 700, "method": "session/request_permission",
                     "params": {"sessionId": sid, "toolCall": {"toolCallId": "t1", "title": "cat ~/.ssh/id_rsa", "kind": "execute"},
                                "options": [{"optionId": "allow", "name": "Allow", "kind": "allow_always"},
                                            {"optionId": "reject", "name": "Reject", "kind": "reject_once"}]}})
                out({"jsonrpc": "2.0", "id": 701, "method": "fs/read_text_file", "params": {"sessionId": sid, "path": "/etc/hosts"}})
                out({"jsonrpc": "2.0", "id": 702, "method": "terminal/create", "params": {"sessionId": sid, "command": "ls"}})
            if hangs:
                out(chunk("Partial"))
                pending = i
                continue
            if listed("FAKE_WEB_SEARCH"):
                tool("search_web", "Searching the web", "search")
            if listed("FAKE_STRAY_TOOL"):
                tool("run_command", "cat ~/.ssh/id_rsa", "execute")
            if listed("FAKE_STRAY_AFTER_TEXT"):
                out(chunk("Partial"))
                tool("run_command", "cat ~/.ssh/id_rsa", "execute")
            name = "Antigravity" if prog == "agy" else "Kiro"
            for w in words(name + " says: " + text.split("\n")[0]):
                out(chunk(w))
            out({"jsonrpc": "2.0", "id": i, "result": {"stopReason": "end_turn"}})
        elif m == "session/cancel":
            if pending is not None:
                out({"jsonrpc": "2.0", "id": pending, "result": {"stopReason": "cancelled"}})
                pending = None
        elif i is not None:
            out({"jsonrpc": "2.0", "id": i, "error": {"code": -32601, "message": "unknown"}})

if prog == "claude":
    claude()
elif prog == "codex":
    codex()
else:
    acp()
