#!/usr/bin/env python3
"""AT-SPI driver for AllInOneIME Settings / firstrun (round 20).
Usage (as the desktop user, session env sourced):
  atspi.py dump [app-substr]          showing controls + labels
  atspi.py tab <name>                 select page tab by name
  atspi.py combo <current> <item>     open combo named <current>, click menu item <item>
  atspi.py click <role> <name>        do default action on showing control
  atspi.py texts                      showing text/password fields with extents
  atspi.py settext-y <y> <value>      set showing text field whose y == <y> (approx +-6)
  atspi.py settext-nth <n> <value>    set n-th showing text field (top-to-bottom)
  atspi.py status                     print showing label texts (settings status line etc.)
"""
import sys, time
import pyatspi

def walk(node, appname, out):
    try:
        role = node.getRoleName()
        name = node.name or ""
    except Exception:
        return
    out.append((appname, node, role, name))
    try:
        n = node.childCount
    except Exception:
        n = 0
    for i in range(n):
        try:
            walk(node.getChildAtIndex(i), appname, out)
        except Exception:
            pass

def all_nodes():
    desktop = pyatspi.Registry.getDesktop(0)
    out = []
    for i in range(desktop.childCount):
        try:
            app = desktop.getChildAtIndex(i)
            walk(app, app.name or "?", out)
        except Exception:
            pass
    return out

def showing(node):
    try:
        return node.getState().contains(pyatspi.STATE_SHOWING)
    except Exception:
        return False

def sensitive(node):
    try:
        return node.getState().contains(pyatspi.STATE_SENSITIVE)
    except Exception:
        return None

def ext(node):
    try:
        e = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
        return (e.x, e.y, e.width, e.height)
    except Exception:
        return None

def text_of(node):
    try:
        t = node.queryText()
        return t.getText(0, t.characterCount)
    except Exception:
        return None

def do_action(node, prefer=("click", "press", "activate", "select")):
    try:
        a = node.queryAction()
    except Exception:
        return False
    names = [a.getName(i) for i in range(a.nActions)]
    for p in prefer:
        if p in names:
            return a.doAction(names.index(p))
    if names:
        return a.doAction(0)
    return False

cmd = sys.argv[1]
nodes = all_nodes()

if cmd == "dump":
    sub = sys.argv[2] if len(sys.argv) > 2 else ""
    for app, node, role, name in nodes:
        if sub and sub not in app:
            continue
        if role in ("application", "frame", "panel", "filler", "scroll pane", "viewport", "split pane", "layered pane", "root pane", "page tab list", "tool bar", "menu bar"):
            if role != "frame":
                continue
        if not showing(node) and role != "frame":
            continue
        extra = ""
        if role in ("text", "password text", "spin button"):
            extra = f" text={text_of(node)!r}"
        print(f"{app} | {role} | {name!r} ext={ext(node)} sensitive={sensitive(node)}{extra}")
elif cmd == "status":
    sub = sys.argv[2] if len(sys.argv) > 2 else "allinoneime"
    for app, node, role, name in nodes:
        if sub not in app:
            continue
        if role == "label" and showing(node) and name.strip():
            print(f"LABEL {name!r} ext={ext(node)}")
elif cmd == "tab":
    want = sys.argv[2]
    for app, node, role, name in nodes:
        if role == "page tab" and name == want:
            # select via parent page tab list selection interface, else action
            ok = False
            try:
                parent = node.parent
                sel = parent.querySelection()
                for i in range(parent.childCount):
                    if parent.getChildAtIndex(i) == node:
                        ok = sel.selectChild(i)
                        break
            except Exception as e:
                print("selection iface failed", e)
            if not ok:
                ok = do_action(node)
            print(f"select tab {want} -> {ok}")
            time.sleep(0.6)
            break
    else:
        print(f"tab {want} NOT FOUND")
elif cmd == "combo":
    cur, item = sys.argv[2], sys.argv[3]
    target = None
    for app, node, role, name in nodes:
        if role == "combo box" and name == cur and showing(node):
            target = node
            break
    if target is None:
        print(f"combo {cur!r} NOT FOUND (showing)")
        # list combos
        for app, node, role, name in nodes:
            if role == "combo box":
                print(" combo:", repr(name), "showing", showing(node), ext(node))
        sys.exit(1)
    print("action combo press", cur, do_action(target, ("press", "click")))
    time.sleep(0.8)
    nodes = all_nodes()
    for app, node, role, name in nodes:
        if role == "menu item" and name == item and showing(node):
            print("action menu item click", item, do_action(node, ("click", "press")))
            time.sleep(0.6)
            break
    else:
        print(f"menu item {item!r} NOT FOUND; showing menu items:")
        for app, node, role, name in nodes:
            if role == "menu item" and showing(node):
                print(" item:", repr(name), ext(node))
        sys.exit(1)
    # report combo now
    nodes = all_nodes()
    for app, node, role, name in nodes:
        if role == "combo box" and showing(node) and name == item:
            print(f"combo selected {cur} -> {item}")
            break
elif cmd == "click":
    role_w, name_w = sys.argv[2], sys.argv[3]
    for app, node, role, name in nodes:
        if role == role_w and name == name_w:
            print(f"action {role} {name!r} sensitive={sensitive(node)} ->", do_action(node))
            time.sleep(0.6)
            break
    else:
        print(f"{role_w} {name_w!r} NOT FOUND showing")
        sys.exit(1)
elif cmd == "texts":
    sub = sys.argv[2] if len(sys.argv) > 2 else "allinoneime"
    fields = []
    for app, node, role, name in nodes:
        if sub in app and role in ("text", "password text") and showing(node):
            fields.append((ext(node), role, name, text_of(node), sensitive(node)))
    for e, role, name, t, s in sorted(fields, key=lambda f: (f[0][1] if f[0] else 0, f[0][0] if f[0] else 0)):
        print(f"{role} name={name!r} ext={e} text={t!r} sensitive={s}")
elif cmd in ("settext-y", "settext-nth"):
    sub = "allinoneime"
    fields = []
    for app, node, role, name in nodes:
        if sub in app and role in ("text", "password text") and showing(node):
            fields.append((ext(node), node, role, name))
    fields.sort(key=lambda f: (f[0][1] if f[0] else 0, f[0][0] if f[0] else 0))
    if cmd == "settext-y":
        y = int(sys.argv[2]); value = sys.argv[3]
        cand = [f for f in fields if f[0] and abs(f[0][1] - y) <= 6]
        if not cand:
            print("no field near y", y, [(f[0], f[2]) for f in fields]); sys.exit(1)
        e, node, role, name = cand[0]
    else:
        n = int(sys.argv[2]); value = sys.argv[3]
        e, node, role, name = fields[n]
    try:
        et = node.queryEditableText()
        et.setTextContents(value)
    except Exception as ex:
        print("setTextContents failed", ex); sys.exit(1)
    time.sleep(0.4)
    print(f"set {role} ext={e} -> {text_of(node)!r}")
