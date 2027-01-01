#!/usr/bin/env python3
"""Takes the windows (argv[1]) and options (argv[2]) and returns how to resume each.

The output is a JSON list of items: {cmd, ws, key, app}.
Every command produced here is a POSIX-quoted string.  helper.py validates the
item again before restoring it, so this file never needs to execute anything.
"""
import glob
import json
import os
import re
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from urllib.parse import urlparse

TERMS = {
    "kitty": "--directory",
    "foot": "--working-directory",
    "alacritty": "--working-directory",
    "ghostty": "--working-directory",
}
SHELLS = {"bash", "zsh", "fish", "sh", "nu", "dash", "ksh", "tcsh", "csh"}
VIEWERS = {"vim", "vi", "nano", "hx", "micro", "less", "man"}
MONITORS = {"htop", "btop", "top", "yazi", "ranger", "nnn", "lf"}
DEV = {"npm run dev", "npm start", "pnpm dev", "yarn dev"}
BROWSER_PATTERNS = (
    "helium", "chrom", "brave", "vivaldi", "firefox", "librewolf",
    "microsoft-edge", "msedge", "opera", "thorium", "waterfox", "floorp",
)
MAX_BUFFERS = 30
MAX_FILES = 40


def out(*a):
    try:
        return subprocess.run(a, capture_output=True, text=True, timeout=3).stdout
    except Exception:
        return ""


def clients():
    """[(app, title, pid)] from the running compositor."""
    if os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        try:
            data = json.loads(out("hyprctl", "clients", "-j") or "[]")
            return [
                (str(c.get("class") or c.get("initialClass") or ""), str(c.get("title") or ""), int(c.get("pid") or 0))
                for c in data if isinstance(c, dict) and c.get("pid")
            ]
        except Exception:
            return []
    if os.environ.get("NIRI_SOCKET"):
        try:
            data = json.loads(out("niri", "msg", "-j", "windows") or "[]")
            return [
                (str(c.get("app_id") or ""), str(c.get("title") or ""), int(c.get("pid") or 0))
                for c in data if isinstance(c, dict) and c.get("pid")
            ]
        except Exception:
            return []
    found = []

    def walk(n):
        if not isinstance(n, dict):
            return
        props = n.get("window_properties") if isinstance(n.get("window_properties"), dict) else {}
        app = n.get("app_id") or props.get("class") or ""
        if n.get("pid") and (n.get("type") in (None, "con", "floating_con")) and (app or n.get("name")):
            found.append((str(app), str(n.get("name") or ""), int(n["pid"])))
        for c in (n.get("nodes") or []) + (n.get("floating_nodes") or []):
            walk(c)

    try:
        walk(json.loads(out("swaymsg", "-t", "get_tree") or "{}"))
    except Exception:
        pass
    return found


def proc_stat(pid):
    try:
        f = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
        return {"ppid": int(f[1]), "tty": int(f[4]), "fg": int(f[5])}
    except Exception:
        return None


def argv(pid):
    try:
        return [a for a in open(f"/proc/{pid}/cmdline", "rb").read().decode(errors="replace").split("\0") if a]
    except Exception:
        return []


def cwd(pid):
    try:
        return os.readlink(f"/proc/{pid}/cwd")
    except Exception:
        return os.path.expanduser("~")


def children(pid):
    result = []
    for p in os.listdir("/proc"):
        if p.isdigit() and (proc_stat(p) or {}).get("ppid") == pid:
            result.append(int(p))
    return result


def descendants(pid, depth=3):
    result, frontier = [], [pid]
    for _ in range(depth):
        nxt = []
        for p in frontier:
            for c in children(p):
                if c not in result:
                    result.append(c)
                    nxt.append(c)
        frontier = nxt
    return result


def nvim(pid):
    """Ask Neovim for its open files and current line."""
    run = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
    expr = "json_encode({'cwd':getcwd(),'cur':expand('%:p'),'line':line('.'),'all':map(getbufinfo({'buflisted':1}),{_,b->b.name})})"
    candidates = [pid] + descendants(pid)
    sockets = []
    for p in candidates:
        sockets += glob.glob(f"{run}/nvim.{p}.*")
    if not sockets:
        for path in glob.glob(f"{run}/nvim.*"):
            base = os.path.basename(path)
            parts = base.split(".")
            if len(parts) >= 3 and parts[1].isdigit() and int(parts[1]) in candidates:
                sockets.append(path)
    for sock in sockets:
        try:
            raw = out("nvim", "--server", sock, "--remote-expr", expr)
            d = json.loads(raw)
        except Exception:
            continue
        if not isinstance(d, dict):
            continue
        folder = d.get("cwd") if isinstance(d.get("cwd"), str) else cwd(pid)
        cur = d.get("cur") if isinstance(d.get("cur"), str) else ""
        if cur and not os.path.isfile(cur):
            cur = ""
        files = []
        all_files = d.get("all") if isinstance(d.get("all"), list) else []
        for f in ([cur] if cur else []) + all_files:
            if not isinstance(f, str) or not f or f == cur:
                continue
            if f.startswith("term://") or not os.path.exists(f):
                continue
            if f not in files:
                files.append(f)
            if len(files) >= MAX_BUFFERS:
                break
        line = d.get("line")
        cmd = ["nvim"]
        if cur and isinstance(line, int) and line > 0:
            cmd.append(f"+{line}")
        cmd += ["--"] + ([cur] if cur else []) + files
        return folder, cmd
    return None


def dev_command(a):
    """Recognise the whitelisted dev commands, including node wrappers."""
    if not isinstance(a, list) or not a:
        return None
    parts = [os.path.basename(str(x)) for x in a]
    if parts[0] in ("node", "nodejs", "bun") and len(parts) >= 2 and parts[1] in ("npm", "pnpm", "yarn"):
        parts = parts[1:]
    name, rest = parts[0], parts[1:]
    if name == "npm" and rest in (["run", "dev"], ["start"]):
        return [name] + rest
    if name in ("pnpm", "yarn") and rest == ["dev"]:
        return [name, "dev"]
    return None


def harmless(a, pid, d):
    """The whitelisted argv to rerun inside a terminal, or [] for folder only."""
    if not a:
        return [], d
    dev = dev_command(a)
    if dev:
        return dev, d
    name = os.path.basename(a[0])
    if name in MONITORS:
        return [name], d
    if name == "nvim" and OPT.get("nvim", True):
        found = nvim(pid)
        if found:
            folder, cmd = found
            if cmd and cmd[-1] == "--":  # nothing listed: keep a folder given to nvim
                dirs = []
                for x in a[1:]:
                    if not x or x[0] in "-+":
                        continue
                    p = os.path.join(d, x)
                    if os.path.isdir(p):
                        dirs.append(os.path.normpath(p))
                if dirs:
                    cmd = cmd + [dirs[0]]
            return cmd, folder
        files = []
        for x in a[1:]:
            if not x or x[0] in "-+":
                continue
            p = x if os.path.isabs(x) else os.path.join(d, x)
            p = os.path.normpath(p)
            if os.path.exists(p) and p not in files:
                files.append(p)
            if len(files) >= MAX_FILES:
                break
        return ["nvim", "--"] + files, d
    if name in VIEWERS:
        files = []
        for x in a[1:]:
            if not x or x[0] in "-+":
                continue
            p = x if os.path.isabs(x) else os.path.join(d, x)
            p = os.path.normpath(p)
            if os.path.exists(p) and p not in files:
                files.append(p)
            if len(files) >= MAX_FILES:
                break
        return [name, "--"] + files, d
    return [], d


WRAPPER_RE = re.compile(r'^(.*);\s*exec\s+"?\$\{SHELL:-sh\}"?\s*$', re.S)


def wrapper_inner(a):
    """Recognise the terminal wrapper written by restore, returning the inner argv."""
    if not a:
        return None
    name = os.path.basename(a[0]).lstrip("-")
    if name not in SHELLS or len(a) < 3 or a[1] != "-c":
        return None
    m = WRAPPER_RE.match(a[2])
    if not m:
        return None
    try:
        inner = shlex.split(m.group(1))
    except Exception:
        return None
    return inner or None


def terminal(term, pid):
    """One command per shell inside the terminal."""
    result = []
    flag = TERMS[term]
    seen_shells = set()
    for sh in descendants(pid):
        s = proc_stat(sh)
        if not s or not s["tty"]:
            continue
        fg = s["fg"]
        if fg <= 0:
            fg = sh
        if fg in seen_shells:
            continue
        seen_shells.add(fg)
        a, d = argv(fg), cwd(fg)
        shell_name = os.path.basename(a[0]).lstrip("-") if a else ""
        inner = wrapper_inner(a) if shell_name in SHELLS else None
        if inner:
            target_pid = fg
            base = os.path.basename(inner[0])
            for desc in [sh] + descendants(sh):
                da = argv(desc)
                if da and os.path.basename(da[0]) == base:
                    target_pid = desc
                    break
            a, d = harmless(inner, target_pid, d)
        elif not a or (shell_name in SHELLS and len(a) == 1):
            a = []
            d = cwd(sh)
        else:
            a, d = harmless(a, fg, d)
        cmd = [term, f"{flag}={d}"]
        if a and OPT.get("terminal", True):
            inner = shlex.join(a) + '; exec "${SHELL:-sh}"'
            cmd += ([] if term in ("kitty", "foot") else ["-e"]) + ["sh", "-c", inner]
        quoted = shlex.join(cmd)
        if quoted not in result:
            result.append(quoted)
    return result


def valid_http_url(url):
    if not isinstance(url, str) or not url:
        return ""
    try:
        u = urlparse(url)
    except Exception:
        return ""
    if u.scheme in ("http", "https") and bool(u.netloc):
        return url
    return ""


def browser_key(app):
    low = str(app).lower().split(".")[-1]
    if any(k in low for k in ("helium",)):
        return "helium"
    if "chrom" in low or "chrome" in low:
        return "chrom"
    if "brave" in low:
        return "brave"
    if "vivaldi" in low:
        return "vivaldi"
    if "firefox" in low:
        return "firefox"
    if "librewolf" in low:
        return "librewolf"
    if "zen" in low and "zenity" not in low:
        return "zen"
    if "edge" in low or "msedge" in low:
        return "edge"
    if "opera" in low:
        return "opera"
    if "thorium" in low:
        return "thorium"
    return ""


def is_browser_app(app):
    low = str(app).lower().split(".")[-1]
    if "zenity" in low:
        return False
    if low in ("zen", "zen-bin", "zen-browser"):
        return True
    return any(b in low for b in BROWSER_PATTERNS)


def url_for(app, title):
    """Find the visible tab address in local history, by title."""
    key = browser_key(app)
    if not key:
        return None
    titles = []
    for t in (title, re.sub(r"\s+[-—–]\s+[^-—–]+$", "", title)):
        if t and t not in titles:
            titles.append(t)
    home = os.path.expanduser("~")
    patterns = (".config/*/*/History", ".config/*/*/*/History",
                ".mozilla/firefox/*/places.sqlite", ".zen/*/places.sqlite", ".librewolf/*/places.sqlite")
    dbs = [p for pat in patterns for p in glob.glob(f"{home}/{pat}")]
    dbs = [p for p in dbs if key in p.lower()]
    for db in sorted(dbs, key=os.path.getmtime, reverse=True):
        with tempfile.TemporaryDirectory() as tmp:
            try:
                for ext in ("", "-wal"):
                    if os.path.exists(db + ext):
                        shutil.copy(db + ext, f"{tmp}/h{ext}")
                con = sqlite3.connect(f"{tmp}/h")
                table, col = ("moz_places", "last_visit_date") if db.endswith(".sqlite") else ("urls", "last_visit_time")
                for t in titles:
                    row = con.execute(f"select url from {table} where title=? order by {col} desc limit 1", (t,)).fetchone()
                    if row:
                        url = valid_http_url(row[0])
                        if url:
                            return url
            except Exception:
                pass
    return None


def quote(value):
    return shlex.quote(str(value))


def main():
    if len(sys.argv) < 2:
        print("[]")
        return
    wins = json.loads(sys.argv[1])
    if not isinstance(wins, list):
        wins = []
    pids = clients()
    items = []
    used_pairs = set()
    used_pids = set()
    terminal_done = set()

    for w in wins:
        if not isinstance(w, dict):
            continue
        app = str(w.get("app") or "")
        title = str(w.get("title") or "")
        low = app.lower().split(".")[-1]

        match = None
        exact = [c for c in pids if c[0] == app and c[1] == title]
        for c in exact:
            if (c[2], c[1]) not in used_pairs:
                match = c
                break
        if match is None:
            for c in pids:
                if c[0] == app and c[2] not in used_pids:
                    match = c
                    break
        if match is None and exact:
            match = exact[0]

        cmds = []
        if low in TERMS and match:
            key_pair = (match[2], "term")
            if key_pair not in terminal_done:
                terminal_done.add(key_pair)
                for c in terminal(low, match[2]):
                    cmds.append((c, c, c))
        elif is_browser_app(app):
            exe = ""
            if match:
                a = argv(match[2])
                if a:
                    try:
                        parts = shlex.split(a[0]) if any(ch.isspace() for ch in a[0]) else [a[0]]
                    except Exception:
                        parts = []
                    exe = parts[0] if parts else ""
            if not exe:
                cand = str(w.get("cmd") or "").strip()
                try:
                    parts = shlex.split(cand)
                    exe = parts[0] if parts else ""
                except Exception:
                    exe = ""
            url = url_for(app, title) if OPT.get("browser", True) else None
            if exe and url:
                cmd = f"{quote(exe)} --new-window {quote(url)}"
                cmds.append((cmd, url, url))
            elif exe:
                cmd = quote(exe)
                cmds.append((cmd, app, app))
            elif url:
                cmds.append((f"{quote(app)} --new-window {quote(url)}", url, url))
        if match:
            used_pairs.add((match[2], match[1]))
            used_pids.add(match[2])
        for cmd, key, _ in cmds or [(w.get("cmd"), app, app)]:
            if not isinstance(cmd, str) or not cmd.strip():
                continue
            app_out = app or "app"
            items.append({"cmd": cmd, "ws": w.get("ws", 1), "key": key if key else app_out, "app": app_out})
    print(json.dumps(items, ensure_ascii=False))


OPT = {}

if __name__ == "__main__":
    try:
        OPT = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
        if not isinstance(OPT, dict):
            OPT = {}
        main()
    except Exception as exc:  # never dump window titles or commands to logs
        sys.stderr.write(f"capture error: {type(exc).__name__}\n")
        sys.exit(1)
