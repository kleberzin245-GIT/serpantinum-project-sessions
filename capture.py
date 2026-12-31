#!/usr/bin/env python3
"""Takes the windows (argv[1]) and options (argv[2]) and returns how to resume each."""
import glob, json, os, re, shlex, shutil, sqlite3, subprocess, sys, tempfile

TERMS = {"kitty": "--directory", "foot": "--working-directory", "alacritty": "--working-directory", "ghostty": "--working-directory"}
SHELLS = {"bash", "zsh", "fish", "sh", "nu"}
VIEWERS = {"vim", "vi", "nano", "hx", "micro", "less", "man"}
MONITORS = {"htop", "btop", "top", "yazi", "ranger"}
DEV = {"npm run dev", "npm start", "pnpm dev", "yarn dev"}
BROWSERS = ("helium", "chrom", "brave", "vivaldi", "firefox", "zen", "librewolf", "edge")

def out(*a):
    try: return subprocess.run(a, capture_output=True, text=True, timeout=3).stdout
    except Exception: return ""

def clients():
    """[(app, title, pid)] from the running compositor."""
    if os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        return [(c["class"], c["title"], c["pid"]) for c in json.loads(out("hyprctl", "clients", "-j") or "[]")]
    if os.environ.get("NIRI_SOCKET"):
        return [(c["app_id"], c["title"], c["pid"]) for c in json.loads(out("niri", "msg", "-j", "windows") or "[]")]
    found = []
    def walk(n):
        if n.get("pid"): found.append((n.get("app_id") or "", n.get("name") or "", n["pid"]))
        for c in n.get("nodes", []) + n.get("floating_nodes", []): walk(c)
    walk(json.loads(out("swaymsg", "-t", "get_tree") or "{}"))
    return found

def stat(pid):
    try:
        f = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
        return {"ppid": int(f[1]), "tty": int(f[4]), "fg": int(f[5])}
    except Exception: return None

def argv(pid):
    try: return [a for a in open(f"/proc/{pid}/cmdline", "rb").read().decode(errors="replace").split("\0") if a]
    except Exception: return []

def cwd(pid):
    try: return os.readlink(f"/proc/{pid}/cwd")
    except Exception: return os.path.expanduser("~")

def children(pid):
    return [int(p) for p in os.listdir("/proc") if p.isdigit() and (stat(p) or {}).get("ppid") == pid]

def nvim(pid):
    """Ask Neovim for its open files and current line."""
    run = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
    expr = "json_encode({'cwd':getcwd(),'cur':expand('%:p'),'line':line('.'),'all':map(getbufinfo({'buflisted':1}),{_,b->b.name})})"
    for p in [pid] + children(pid):
        for sock in glob.glob(f"{run}/nvim.{p}.*"):
            try: d = json.loads(out("nvim", "--server", sock, "--remote-expr", expr))
            except ValueError: continue
            cur = d["cur"] if os.path.isfile(d["cur"]) else ""
            files = ([cur] if cur else []) + [f for f in d["all"] if f != cur and os.path.exists(f)]
            return d["cwd"], ["nvim"] + ([f"+{d['line']}"] if cur else []) + ["--"] + files
    return None

def harmless(a, pid, d):
    """The command to rerun, or [] to reopen only the folder."""
    name = os.path.basename(a[0])
    if " ".join(a) in DEV: return " ".join(a).split(), d
    if name in MONITORS: return [name], d
    if name == "nvim" and OPT.get("nvim", True):
        found = nvim(pid)
        if found:
            folder, cmd = found
            if cmd[-1] == "--":   # nothing listed: keep a folder given to nvim
                dirs = [os.path.join(d, x) for x in a[1:] if x[0] not in "-+" and os.path.isdir(os.path.join(d, x))]
                if dirs: cmd = cmd + [os.path.normpath(dirs[0])]
            return cmd, folder
    if name in VIEWERS | {"nvim"}:
        files = [x for x in a[1:] if x[0] not in "-+"]
        return [name, "--", *files], d
    return [], d

def terminal(term, pid):
    """One command per shell inside the terminal."""
    result = []
    for sh in children(pid):
        s = stat(sh)
        if not s or not s["tty"]: continue
        fg = s["fg"]
        a, d = argv(fg), cwd(fg)
        if not a or os.path.basename(a[0]).lstrip("-") in SHELLS and len(a) == 1: a = []
        else: a, d = harmless(a, fg, d)
        flag = TERMS[term]
        cmd = [term, f"{flag}={d}"]
        if a and OPT.get("terminal", True):
            inner = shlex.join(a) + '; exec "${SHELL:-sh}"'
            cmd += ([] if term in ("kitty", "foot") else ["-e"]) + ["sh", "-c", inner]
        result.append(shlex.join(cmd))
    return result

def url_for(app, title):
    """Find the visible tab address in local history, by title."""
    titles = [title, re.sub(r"\s+[-—–]\s+[^-—–]+$", "", title)]
    home = os.path.expanduser("~")
    dbs = [p for pat in (".config/*/*/History", ".config/*/*/*/History", ".mozilla/firefox/*/places.sqlite", ".zen/*/places.sqlite", ".librewolf/*/places.sqlite") for p in glob.glob(f"{home}/{pat}")]
    key = app.lower().split(".")[-1].split("-")[0]
    dbs = [p for p in dbs if key in p.lower()] or dbs
    for db in sorted(dbs, key=os.path.getmtime, reverse=True):
        with tempfile.TemporaryDirectory() as tmp:
            try:
                for ext in ("", "-wal"):
                    if os.path.exists(db + ext): shutil.copy(db + ext, f"{tmp}/h{ext}")
                con = sqlite3.connect(f"{tmp}/h")
                table, col = ("moz_places", "last_visit_date") if db.endswith(".sqlite") else ("urls", "last_visit_time")
                for t in titles:
                    row = con.execute(f"select url from {table} where title=? order by {col} desc limit 1", (t,)).fetchone()
                    if row: return row[0]
            except Exception: pass
    return None

OPT = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}

def main():
    wins = json.loads(sys.argv[1])
    pids = clients()
    items, done = [], set()
    for w in wins:
        app, title = w["app"], w["title"]
        match = next((c for c in pids if c[0] == app and c[1] == title and (c[2], c[1]) not in done), None) or next((c for c in pids if c[0] == app), None)
        low = app.lower().split(".")[-1]
        cmds = []
        if low in TERMS and match:
            if (match[2], "term") in done: continue
            done.add((match[2], "term"))
            cmds = [(c, c, c) for c in terminal(low, match[2])]
        elif any(b in low for b in BROWSERS):
            exe = argv(match[2])[:1] if match else []
            exe = exe[0].split(" ")[0] if exe else w["cmd"]
            url = url_for(app, title) if OPT.get("browser", True) else None
            base = shlex.quote(exe) if exe != w["cmd"] else exe
            if url: cmds = [(f"{base} --new-window {shlex.quote(url)}", url, url)]
        if match: done.add((match[2], match[1]))
        for cmd, key, _ in cmds or [(w["cmd"], app, app)]:
            items.append({"cmd": cmd, "ws": w["ws"], "key": key, "app": app})
    print(json.dumps(items))

main()
