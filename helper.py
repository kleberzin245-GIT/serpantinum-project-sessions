#!/usr/bin/env python3
"""Validation, restore planning, history storage and import/export for Project Sessions.

Nothing here executes user supplied commands.  Commands are parsed into argv
arrays, checked against strict rules and only then handed to QML for
Quickshell.execDetached().  The same validator is used on import, on manual
edit and again right before restoring.
"""
import json
import os
import re
import shlex
import shutil
import sys
import tempfile
import time
from datetime import datetime, timezone
from urllib.parse import urlparse

MAX_CMD = 4096
MAX_ITEMS = 100
MAX_SESSIONS = 300
MAX_FILE_BYTES = 2 * 1024 * 1024
MAX_TRANSFER_BYTES = 5 * 1024 * 1024
MAX_STDIN_BYTES = 8 * 1024 * 1024
HISTORY_LIMIT = 100
EXPORT_VERSION = 2

TERMS = {
    "kitty": "--directory",
    "foot": "--working-directory",
    "alacritty": "--working-directory",
    "ghostty": "--working-directory",
}
# Terminal emulators that are not handled by TERMS.  They may only be opened
# without arguments; passing commands/flags through them would bypass the
# allowlist.  Desktop entries with Categories=TerminalEmulator are detected
# dynamically as well.
UNSUPPORTED_TERMINALS = {
    "gnome-terminal", "gnome-terminal-server", "kgx", "konsole",
    "xfce4-terminal", "xterm", "uxterm", "wezterm", "tilix", "terminator",
    "qterminal", "lxterminal", "lxqt-terminal", "sakura", "st", "ptyxis",
    "blackbox", "cool-retro-term", "urxvt", "rxvt", "termite", "footclient",
    "rio", "contour", "hyper", "tabby", "terminology", "roxterm", "guake",
    "tilda", "yakuake", "mlterm", "eterm", "aterm", "wayst", "mate-terminal",
    "kitty-open",
    "org.gnome.console", "org.gnome.terminal", "com.raggesilver.blackbox",
    "org.wezfurlong.wezterm", "org.contourterminal.contour",
    "io.elementary.terminal", "org.kde.konsole", "org.xfce.terminal",
}
SHELLS = {"bash", "zsh", "fish", "sh", "nu", "dash", "ksh", "tcsh", "csh"}
EDITORS = {"nvim", "vim", "vi", "nano", "hx", "micro", "less", "man"}
MONITORS = {"htop", "btop", "top"}
FILE_MANAGERS = {"yazi", "ranger", "nnn", "lf"}
BROWSER_PATTERNS = (
    "helium", "chrom", "brave", "vivaldi", "firefox", "librewolf",
    "microsoft-edge", "msedge", "opera", "thorium", "waterfox", "floorp",
)
BROWSER_ALIASES = {
    "helium": ["helium-browser"],
    "brave": ["brave-browser"],
    "zen": ["zen-browser"],
    "edge": ["microsoft-edge"],
    "chrome": ["google-chrome", "chromium"],
    "chromium": ["chromium-browser"],
    "firefox": ["firefox-esr"],
}
BROWSER_FLAGS = {"--new-window", "--new-tab", "--incognito", "--private-window"}

DENY = {
    "sh", "bash", "zsh", "fish", "dash", "ksh", "csh", "tcsh", "nu",
    "busybox", "env", "xargs", "sudo", "su", "doas", "pkexec",
    "python", "python2", "python3", "perl", "ruby", "node", "nodejs",
    "deno", "bun", "php", "lua", "luajit", "tclsh", "wish", "osascript",
    "powershell", "pwsh", "cmd", "wsl", "systemd-run", "setsid", "nohup",
    "timeout", "nice", "ionice", "strace", "gdb", "ssh", "scp", "nc",
    "ncat", "socat", "curl", "wget", "rm", "dd", "mv", "cp", "chmod",
    "chown", "kill", "pkill", "mkfs", "mount", "umount", "chroot",
    # compositor control, launchers and tools that execute commands/scripts
    "niri", "hyprctl", "hyprland", "sway", "swaymsg", "riverctl", "wayfire",
    "labwc", "gapplication", "gtk-launch", "jshell", "jconsole", "cmake-gui",
    "gnome-disks", "winetricks", "lutris", "blender", "xwayland",
}
DENY_PREFIXES = ("gimp-console", "emacs", "xemacs")
SCRIPTABLE_EDITORS = {
    "emacs", "emacsclient", "xemacs", "xemacsclient",
    "vim", "nvim", "vi", "gvim",
}
DESKTOP_WRAPPERS = {
    "env", "sh", "bash", "zsh", "fish", "dash", "sudo", "pkexec", "flatpak",
    "snap", "systemd-run", "uwsm", "uwsm-app", "nix", "nix-shell",
    "gtk-launch", "xdg-open", "gio", "python", "python3", "node", "java",
    "wine", "electron", "dex",
}
SYSTEM_ROOTS = (
    "/usr/", "/opt/", "/snap/", "/nix/store/", "/gnu/store/",
    "/var/lib/flatpak/", "/bin/", "/sbin/", "/lib/", "/lib64/",
)
DANGEROUS_FLAG = re.compile(
    r"^-{1,2}(gpu-launcher|renderer-cmd-prefix|utility-cmd-prefix|zygote-cmd-prefix|"
    r"plugin-launcher|ppapi-plugin-launcher|browser-subprocess-path|inspect|inspect-brk|"
    r"eval|command|exec|launcher|extraintf|script|run-script|use-cmd-prefix|cmd-prefix|"
    r"command-prefix|remote-debugging-pipe|disable-web-security)",
    re.I,
)
# Always rejected on desktop apps.  "--" is not listed here because it is a
# normal end-of-options marker for a few launchers (e.g. mpv); it still has to
# be declared in the app's .desktop entry because the blanket skip is gone.
GENERIC_EXEC_FLAGS = {"-e", "-x", "-c", "-E"}
FIELD_CODE = re.compile(r"^%[fFuUdDnNickvm]$")
SCHEME_ARG = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*:")
SAFE_NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9._+-]*$")
SAFE_ID = re.compile(r"^[A-Za-z0-9_.-]{1,64}$")
REASONS = {
    "invalid", "unsupported", "unavailable", "timeout", "launch_failed",
    "permission", "canceled", "validation_failed", "unknown",
}
HISTORY_KINDS = {"resume", "capture", "update"}

_DESKTOP_CACHE = None
_DESKTOP_INFO = {}


class CmdError(Exception):
    def __init__(self, code, detail=""):
        super().__init__(detail)
        self.code = code
        self.detail = detail


def emit(obj):
    print(json.dumps(obj, ensure_ascii=False))


def reject_json_constant(_value):
    raise ValueError("invalid JSON constant")


def read_stdin_json():
    try:
        raw = sys.stdin.read(MAX_STDIN_BYTES + 1)
        if len(raw) > MAX_STDIN_BYTES:
            return None
        return json.loads(raw, parse_constant=reject_json_constant) if raw.strip() else None
    except Exception:
        return None


def clean_text(value, limit):
    if value is None:
        return ""
    s = re.sub(r"[\x00-\x1f\x7f]+", " ", str(value))
    s = re.sub(r"\s+", " ", s).strip()
    return s[:limit]


def clean_cmd(value):
    if not isinstance(value, str):
        return ""
    s = re.sub(r"[\x00-\x1f\x7f]+", " ", value).strip()
    if len(s) > MAX_CMD:
        return ""
    return s


def clean_id(value):
    if not isinstance(value, str):
        return ""
    s = value.strip()
    return s if SAFE_ID.fullmatch(s) else ""


def clean_cwd(value):
    home = os.path.expanduser("~")
    if not isinstance(value, str) or not value or len(value) > 4096:
        return home
    if any(c in value for c in "\x00\r\n"):
        return home
    p = os.path.expanduser(value)
    if not os.path.isabs(p) or not os.path.isdir(p):
        return home
    return p


# ---------------------------------------------------------------- validation

def split_cmd(cmd):
    if not isinstance(cmd, str):
        raise CmdError("invalid", "not a string")
    if not cmd.strip() or len(cmd) > MAX_CMD:
        raise CmdError("invalid", "empty or too long")
    if any(c in cmd for c in "\x00\n\r"):
        raise CmdError("invalid", "control characters")
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=";&|<>()")
    lex.whitespace_split = True
    lex.commenters = ""
    try:
        tokens = list(lex)
    except ValueError:
        raise CmdError("invalid", "unbalanced quotes")
    if not tokens:
        raise CmdError("invalid", "empty")
    for t in tokens:
        if t and all(c in ";&|<>()" for c in t):
            raise CmdError("unsupported", "shell operators")
    return tokens


def _exec_tokens(exec_line):
    try:
        tokens = shlex.split(exec_line, posix=True)
    except ValueError:
        return None
    while tokens and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", tokens[0]):
        tokens = tokens[1:]
    return tokens or None


def is_denied(name):
    return name in DENY or any(name.startswith(p) for p in DENY_PREFIXES)


def desktop_programs():
    """Return visible .desktop programs and cache their declared arguments.

    Only arguments that appear in the application's own desktop entry are
    allowed later; this keeps captured commands working while rejecting
    crafted flags/subcommands (e.g. --batch, -e, install-extension, spawn-sh).
    """
    global _DESKTOP_CACHE, _DESKTOP_INFO
    if _DESKTOP_CACHE is not None:
        return _DESKTOP_CACHE
    home = os.path.expanduser("~")
    dirs = [
        os.path.join(home, ".local/share/applications"),
        "/usr/local/share/applications",
        "/usr/share/applications",
        "/var/lib/flatpak/exports/share/applications",
        os.path.join(home, ".local/share/flatpak/exports/share/applications"),
    ]
    progs = set()
    info = {}
    for base in dirs:
        if not os.path.isdir(base):
            continue
        for root, subdirs, files in os.walk(base):
            if root[len(base):].count(os.sep) > 4:
                subdirs[:] = []
                continue
            for fn in files:
                if not fn.endswith(".desktop"):
                    continue
                path = os.path.join(root, fn)
                try:
                    with open(path, "r", encoding="utf-8", errors="replace") as f:
                        text = f.read(65536)
                except OSError:
                    continue
                section = ""
                hidden = False
                nodisplay = False
                entry_type = ""
                categories = ""
                main_exec = ""
                all_execs = []
                for line in text.splitlines():
                    line = line.strip()
                    if line.startswith("[") and line.endswith("]"):
                        section = line[1:-1]
                        continue
                    if section == "Desktop Entry":
                        if line.startswith("Hidden=") and line[7:].strip().lower() == "true":
                            hidden = True
                        elif line.startswith("NoDisplay=") and line[10:].strip().lower() == "true":
                            nodisplay = True
                        elif line.startswith("Type="):
                            entry_type = line[5:].strip()
                        elif line.startswith("Categories="):
                            categories = line[11:].strip()
                        elif line.startswith("Exec="):
                            ex = line[5:].strip()
                            if ex:
                                all_execs.append(ex)
                                if not main_exec:
                                    main_exec = ex
                    elif section.startswith("Desktop Action ") and line.startswith("Exec="):
                        ex = line[5:].strip()
                        if ex:
                            all_execs.append(ex)
                if hidden or nodisplay or (entry_type and entry_type != "Application"):
                    continue
                main_tokens = _exec_tokens(main_exec) if main_exec else None
                if not main_tokens:
                    continue
                base_name = os.path.basename(main_tokens[0]).lower()
                if not SAFE_NAME.fullmatch(base_name) or base_name in DESKTOP_WRAPPERS or is_denied(base_name):
                    continue
                meta = info.setdefault(base_name, {"tokens": set(), "terminal": False})
                if (base_name in TERMS or base_name in UNSUPPORTED_TERMINALS
                        or "TerminalEmulator" in categories.split(";")
                        or "terminal" in base_name or "console" in base_name
                        or base_name.endswith("term")):
                    meta["terminal"] = True
                for ex in all_execs:
                    tokens = _exec_tokens(ex)
                    if not tokens:
                        continue
                    if os.path.basename(tokens[0]).lower() != base_name:
                        continue
                    meta["tokens"].update(tokens[1:])
    for name, meta in info.items():
        if meta["terminal"]:
            continue
        if name in SCRIPTABLE_EDITORS or name.startswith(("emacs", "xemacs")):
            continue
        progs.add(name)
    _DESKTOP_CACHE = progs
    _DESKTOP_INFO = info
    return progs


def desktop_info(name):
    desktop_programs()
    return _DESKTOP_INFO.get(name, {"tokens": set(), "terminal": False})


def is_terminal_program(name):
    if name in UNSUPPORTED_TERMINALS:
        return True
    return bool(desktop_info(name).get("terminal"))


def which_exe(token):
    if not isinstance(token, str) or not token or "\x00" in token:
        return None
    if "/" in token:
        if not os.path.isabs(token):
            return None
        try:
            if not os.path.isfile(token) or not os.access(token, os.X_OK):
                return None
            return os.path.realpath(token)
        except OSError:
            return None
    found = shutil.which(token)
    return os.path.realpath(found) if found else None


def safe_exe_path(raw, real):
    if any(real == r.rstrip("/") or real.startswith(r) for r in SYSTEM_ROOTS):
        return True
    # Bare names must resolve to a system path, so an earlier user-writable
    # PATH entry cannot shadow nvim/xterm/etc.  Explicit paths outside the
    # system roots are only accepted when PATH resolves the same basename to
    # that exact file.
    if "/" not in raw:
        return False
    base = os.path.basename(raw)
    found = shutil.which(base)
    return bool(found and os.path.realpath(found) == real)


def resolve_exe(raw, base, browser=False):
    if "/" in raw:
        real = which_exe(raw)
        if real is None:
            return None
        if not safe_exe_path(raw, real):
            raise CmdError("unsupported", "executable path is not allowed")
        return real
    if not SAFE_NAME.fullmatch(raw):
        raise CmdError("unsupported", "invalid program name")
    found = shutil.which(raw)
    if found:
        real = os.path.realpath(found)
        if not safe_exe_path(raw, real):
            raise CmdError("unsupported", "executable path is not allowed")
        return real
    if browser:
        for alt in BROWSER_ALIASES.get(base, []):
            found = shutil.which(alt)
            if found and is_browser_name(alt):
                real = os.path.realpath(found)
                if not safe_exe_path(alt, real):
                    raise CmdError("unsupported", "executable path is not allowed")
                return real
    return None


def is_browser_name(name):
    low = name.lower()
    if "zenity" in low:
        return False
    if low in ("zen", "zen-bin", "zen-browser"):
        return True
    return any(p in low for p in BROWSER_PATTERNS)


def valid_url(value):
    if not isinstance(value, str) or not value or len(value) > 2048:
        return False
    if any(c in value for c in "\x00\r\n"):
        return False
    try:
        u = urlparse(value)
    except ValueError:
        return False
    return u.scheme in ("http", "https") and bool(u.netloc)


def dev_form(tokens):
    if not tokens:
        return None
    name = os.path.basename(tokens[0])
    rest = tokens[1:]
    if name == "npm" and rest in (["run", "dev"], ["start"]):
        return [name] + rest
    if name in ("pnpm", "yarn") and rest == ["dev"]:
        return [name, "dev"]
    return None


def valid_file_arg(value):
    if not isinstance(value, str) or not value or len(value) > 1024:
        return False
    return not any(c in value for c in "\x00\r\n")


def validate_editor_args(args):
    out = []
    files = 0
    after_sep = False
    for a in args:
        if a == "--" and not after_sep:
            after_sep = True
            out.append("--")
            continue
        if not after_sep and re.fullmatch(r"\+\d{1,7}", a):
            out.append(a)
            continue
        if not after_sep and (a.startswith("-") or a.startswith("+")):
            raise CmdError("unsupported", "editor option not allowed")
        if not valid_file_arg(a):
            raise CmdError("unsupported", "bad file argument")
        files += 1
        if files > 60:
            raise CmdError("unsupported", "too many files")
        out.append(a)
    return out


def validate_app_args(name, args):
    """Validate arguments for a visible desktop application.

    Flags and literal positional tokens are accepted only when the app's own
    .desktop entry declares them; arbitrary paths/URLs may be opened.  This
    blocks command/script flags (--batch, -e, --install-extension, ...) and
    compositor/launcher subcommands while keeping normal saved commands.
    """
    allowed = desktop_info(name).get("tokens", set())
    for a in args:
        if not valid_file_arg(a):
            raise CmdError("unsupported", "bad argument")
        if a.startswith("-"):
            if a in GENERIC_EXEC_FLAGS or DANGEROUS_FLAG.match(a):
                raise CmdError("unsupported", "flag not allowed")
            if a not in allowed:
                raise CmdError("unsupported", "flag not allowed")
            continue
        if SCHEME_ARG.match(a):
            if not valid_url(a):
                raise CmdError("unsupported", "url scheme not allowed")
            continue
        if a in allowed:
            continue
        if "/" in a or a.startswith("~") or a in (".", ".."):
            continue
        raise CmdError("unsupported", "argument not allowed")


def validate_browser_args(args):
    urls = 0
    for a in args:
        if not valid_file_arg(a):
            raise CmdError("unsupported", "bad argument")
        if a in BROWSER_FLAGS:
            continue
        if a.startswith("-"):
            raise CmdError("unsupported", "browser flag not allowed")
        if not valid_url(a):
            raise CmdError("unsupported", "browser url must be http or https")
        urls += 1
        if urls > 1:
            raise CmdError("unsupported", "too many urls")
    # A browser URL restored into an already-running instance can be swallowed
    # by the existing window. Force a new window unless the save already asks
    # for a new window/tab. The flag is part of the allowed browser flags.
    if urls == 1 and "--new-window" not in args and "--new-tab" not in args:
        args = ["--new-window"] + args
    return args


def validate_inner(tokens):
    """Whitelisted command to rerun inside a terminal, or None for folder-only."""
    if not tokens:
        return None
    try:
        base = os.path.basename(tokens[0])
        dev = dev_form(tokens)
        if dev:
            exe = resolve_exe(tokens[0], base)
            return [exe] + tokens[1:] if exe else None
        if base in EDITORS:
            args = validate_editor_args(tokens[1:])
            exe = resolve_exe(tokens[0], base)
            return [exe] + args if exe else None
        if base in MONITORS:
            if tokens[1:]:
                return None
            exe = resolve_exe(tokens[0], base)
            return [exe] if exe else None
        if base in FILE_MANAGERS:
            args = tokens[1:]
            if len(args) > 10 or any(a.startswith("-") for a in args):
                return None
            exe = resolve_exe(tokens[0], base)
            if not exe:
                return None
            for a in args:
                if not valid_file_arg(a):
                    return None
            return [exe] + args
    except CmdError:
        return None
    return None


def default_terminal_argv(inner_argv):
    """Wrap a terminal-only command in the first available terminal."""
    for term in ("kitty", "foot", "alacritty", "ghostty"):
        exe = resolve_exe(term, term)
        if not exe:
            continue
        flag = TERMS[term]
        home = os.path.expanduser("~")
        script = shlex.join(inner_argv) + '; exec "${SHELL:-sh}"'
        extra = [] if term in ("kitty", "foot") else ["-e"]
        return [exe, f"{flag}={home}"] + extra + ["sh", "-c", script]
    return None


def terminalize(argv):
    wrapped = default_terminal_argv(argv)
    if not wrapped:
        raise CmdError("unavailable", "no terminal installed")
    return "terminal", wrapped


def validate_terminal(tokens, term):
    flag = TERMS[term]
    cwd = None
    inner = None
    i = 1
    while i < len(tokens):
        t = tokens[i]
        if t.startswith(flag + "="):
            cwd = t[len(flag) + 1:]
            i += 1
        elif t == flag and i + 1 < len(tokens):
            cwd = tokens[i + 1]
            i += 2
        elif t == "-e" and term not in ("kitty", "foot"):
            i += 1
        elif t == "sh" and i + 2 < len(tokens) and tokens[i + 1] == "-c":
            script = tokens[i + 2]
            suffix = '; exec "${SHELL:-sh}"'
            if not script.endswith(suffix):
                raise CmdError("unsupported", "terminal command not allowed")
            try:
                inner = validate_inner(split_cmd(script[:-len(suffix)]))
            except CmdError:
                inner = None
            if not inner:
                raise CmdError("unsupported", "terminal command not allowed")
            i += 3
            if i < len(tokens):
                raise CmdError("unsupported", "terminal options not allowed")
            break
        else:
            raise CmdError("unsupported", "terminal options not allowed")
    cwd = clean_cwd(cwd)
    exe = resolve_exe(tokens[0], term)
    if not exe:
        raise CmdError("unavailable", term + " not installed")
    argv = [exe, f"{flag}={cwd}"]
    if inner:
        script = shlex.join(inner) + '; exec "${SHELL:-sh}"'
        argv += ([] if term in ("kitty", "foot") else ["-e"]) + ["sh", "-c", script]
    return "terminal", argv


def validate_direct(tokens):
    raw = tokens[0]
    base = os.path.basename(raw)
    base_low = base.lower()
    if "/" not in raw and not SAFE_NAME.fullmatch(raw):
        raise CmdError("unsupported", "invalid program name")
    if is_denied(base_low):
        raise CmdError("unsupported", "program not allowed")
    dev = dev_form(tokens)
    if dev:
        exe = resolve_exe(raw, base_low)
        if not exe:
            raise CmdError("unavailable", "dev tool not installed")
        return terminalize([exe] + tokens[1:])
    if base_low in EDITORS:
        args = validate_editor_args(tokens[1:])
        exe = resolve_exe(raw, base_low)
        if not exe:
            raise CmdError("unavailable", base_low + " not installed")
        return terminalize([exe] + args)
    if base_low in MONITORS:
        if tokens[1:]:
            raise CmdError("unsupported", "monitor options not allowed")
        exe = resolve_exe(raw, base_low)
        if not exe:
            raise CmdError("unavailable", base_low + " not installed")
        return terminalize([exe])
    if base_low in FILE_MANAGERS:
        args = tokens[1:]
        if len(args) > 10 or any(a.startswith("-") for a in args) or not all(valid_file_arg(a) for a in args):
            raise CmdError("unsupported", "file manager arguments not allowed")
        exe = resolve_exe(raw, base_low)
        if not exe:
            raise CmdError("unavailable", base_low + " not installed")
        return terminalize([exe] + args)
    if is_browser_name(base_low):
        args = [a for a in tokens[1:] if not FIELD_CODE.match(a)]
        args = validate_browser_args(args)
        exe = resolve_exe(raw, base_low, browser=True)
        if not exe:
            raise CmdError("unavailable", base_low + " not installed")
        return "browser", [exe] + args
    progs = desktop_programs()
    if is_terminal_program(base_low):
        if tokens[1:]:
            raise CmdError("unsupported", "terminal options not allowed")
        exe = resolve_exe(raw, base_low)
        if not exe:
            raise CmdError("unavailable", base_low + " not installed")
        return "app", [exe]
    if base_low in progs:
        args = [a for a in tokens[1:] if not FIELD_CODE.match(a)]
        if len(args) > 30:
            raise CmdError("unsupported", "too many arguments")
        validate_app_args(base_low, args)
        exe = resolve_exe(raw, base_low)
        if not exe:
            raise CmdError("unavailable", base_low + " not installed")
        return "app", [exe] + args
    if "/" in raw:
        # unknown explicit path: distinguish unsafe existing path from missing
        real = which_exe(raw)
        if real is not None:
            if not safe_exe_path(raw, real):
                raise CmdError("unsupported", "executable path is not allowed")
            raise CmdError("unsupported", "program is not an allowed app")
        raise CmdError("unavailable", base_low + " not installed")
    found = shutil.which(raw)
    if found:
        raise CmdError("unsupported", "program is not an allowed app")
    raise CmdError("unavailable", base_low + " not installed")


def validate_item(item):
    if not isinstance(item, dict):
        return {"ok": False, "error": "invalid", "detail": "not an object"}
    app = clean_text(item.get("app"), 64)
    result_app = {"app": app}
    cmd = item.get("cmd")
    if not isinstance(cmd, str) or not cmd.strip() or len(cmd) > MAX_CMD:
        return {"ok": False, "error": "invalid", "detail": "bad command", **result_app}
    if any(c in cmd for c in "\x00\n\r"):
        return {"ok": False, "error": "invalid", "detail": "control characters", **result_app}
    try:
        tokens = split_cmd(cmd)
        base = os.path.basename(tokens[0]).lower()
        if base in TERMS:
            kind, argv = validate_terminal(tokens, base)
        else:
            kind, argv = validate_direct(tokens)
    except CmdError as exc:
        return {"ok": False, "error": exc.code, "detail": exc.detail, **result_app}
    if not argv or not all(isinstance(a, str) and a != "" for a in argv):
        return {"ok": False, "error": "invalid", "detail": "empty argv", **result_app}
    if not result_app["app"]:
        result_app["app"] = os.path.basename(argv[0])
    return {"ok": True, "kind": kind, "argv": argv, **result_app}


def cmd_plan(payload):
    if isinstance(payload, dict):
        items = payload.get("items")
    else:
        items = payload
    if not isinstance(items, list):
        return {"ok": False, "error": "bad_input", "results": []}
    if len(items) > MAX_ITEMS:
        return {"ok": False, "error": "too_many_items", "results": []}
    results = []
    for i, item in enumerate(items):
        res = validate_item(item)
        res["index"] = i
        results.append(res)
    return {"ok": True, "results": results}


# ---------------------------------------------------------------- import / export

def clamp_int(value, lo, hi, default=0):
    if isinstance(value, bool):
        return default
    try:
        n = int(value)
    except (TypeError, ValueError):
        return default
    return max(lo, min(hi, n))


def valid_ts(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    try:
        n = int(value)
    except (OverflowError, ValueError):
        return None
    if n <= 0 or n > 10 ** 14:
        return None
    return n


def app_from_cmd(cmd):
    try:
        tokens = shlex.split(cmd)
    except Exception:
        tokens = cmd.split()
    if not tokens:
        return ""
    return clean_text(os.path.basename(tokens[0]), 64)


def sanitize_item(raw):
    """Returns (item, error_code).  error_code is '' when the item can be stored."""
    if not isinstance(raw, dict):
        return None, "invalid"
    cmd = clean_cmd(raw.get("cmd"))
    if not cmd:
        return None, "invalid"
    item = {
        "cmd": cmd,
        "ws": clamp_int(raw.get("ws"), 1, 99, 1),
        "key": clean_text(raw.get("key"), 512) if isinstance(raw.get("key"), str) else "",
        "app": clean_text(raw.get("app"), 64) or app_from_cmd(cmd),
    }
    res = validate_item(item)
    if not res["ok"] and res["error"] in ("invalid", "unsupported"):
        return None, res["error"]
    return item, ""


def sanitize_profile(raw):
    if not isinstance(raw, dict):
        return None
    name = clean_text(raw.get("name"), 40)
    if not name:
        return None
    return {"id": clean_id(raw.get("id")) or "p-" + secrets_token(), "name": name}


def secrets_token():
    import secrets
    return secrets.token_hex(4)


def sanitize_profiles(raw):
    out, ids, names = [], set(), set()
    if not isinstance(raw, list):
        return out
    for p in raw:
        if len(out) >= 50:
            break
        item = sanitize_profile(p)
        if not item:
            continue
        if item["id"] in ids or item["name"].lower() in names:
            continue
        ids.add(item["id"])
        names.add(item["name"].lower())
        out.append(item)
    return out


def sanitize_history_entry(raw, force_id=True):
    if not isinstance(raw, dict):
        return None
    kind = raw.get("kind")
    if kind not in HISTORY_KINDS:
        return None
    ts = valid_ts(raw.get("ts")) or int(time.time() * 1000)
    name = clean_text(raw.get("name"), 80) or "Session"
    details = []
    raw_details = raw.get("details")
    if isinstance(raw_details, list):
        for d in raw_details[:16]:
            if not isinstance(d, dict):
                continue
            app = clean_text(d.get("app"), 40)
            reason = d.get("reason") if d.get("reason") in REASONS else "unknown"
            details.append({"app": app, "reason": reason})
    entry = {
        "id": clean_id(raw.get("id")) if not force_id else "",
        "ts": ts,
        "kind": kind,
        "sessionId": clean_id(raw.get("sessionId")),
        "name": name,
        "ok": raw.get("ok") is True,
        "opened": clamp_int(raw.get("opened"), 0, 500, 0),
        "failed": clamp_int(raw.get("failed"), 0, 500, 0),
        "skipped": clamp_int(raw.get("skipped"), 0, 500, 0),
        "durationMs": clamp_int(raw.get("durationMs"), 0, 3600000, 0),
        "canceled": raw.get("canceled") is True,
        "details": details,
    }
    if not entry["id"]:
        entry["id"] = f"h{ts}-{secrets_token()}"
    return entry


def sanitize_history(raw):
    out, ids = [], set()
    if not isinstance(raw, list):
        return out
    for entry in raw:
        item = sanitize_history_entry(entry, force_id=False)
        if not item or item["id"] in ids:
            continue
        ids.add(item["id"])
        out.append(item)
        if len(out) >= HISTORY_LIMIT:
            break
    out.sort(key=lambda e: e["ts"], reverse=True)
    return out


def sanitize_session_import(raw, index, report):
    if not isinstance(raw, dict):
        report["skippedSessions"] += 1
        return None
    name = clean_text(raw.get("name"), 80) or "Imported session"
    items_in = raw.get("items")
    if not isinstance(items_in, list):
        report["skippedSessions"] += 1
        return None
    items, seen_cmds = [], set()
    if len(items_in) > MAX_ITEMS:
        report["skippedItems"] += len(items_in) - MAX_ITEMS
    for raw_item in items_in[:MAX_ITEMS]:
        item, err = sanitize_item(raw_item)
        if err:
            report["skippedItems"] += 1
            if len(report["issues"]) < 20:
                report["issues"].append({
                    "session": name,
                    "app": clean_text((raw_item or {}).get("app"), 40) if isinstance(raw_item, dict) else "",
                    "error": err,
                })
            continue
        # keep duplicates only when they differ in workspace/cmd
        sig = (item["ws"], item["cmd"])
        if sig in seen_cmds:
            continue
        seen_cmds.add(sig)
        items.append(item)
    if not items:
        report["skippedSessions"] += 1
        return None
    session = {
        "id": clean_id(raw.get("id")) or f"imp-{int(time.time() * 1000)}-{index}-{secrets_token()}",
        "name": name,
        "only": clamp_int(raw.get("only"), 0, 99, 0),
        "items": items,
    }
    profile = clean_id(raw.get("profile"))
    if profile:
        session["profile"] = profile
    for key in ("createdAt", "updatedAt", "lastUsedAt"):
        ts = valid_ts(raw.get(key))
        if ts:
            session[key] = ts
    report["sessions"] += 1
    return session


def cmd_import(path):
    target = expand_path(path)
    if target is None:
        return {"ok": False, "error": "bad_path"}
    try:
        if not os.path.exists(target):
            return {"ok": False, "error": "not_found"}
        if os.path.isdir(target):
            return {"ok": False, "error": "is_dir"}
        size = os.path.getsize(target)
    except OSError:
        return {"ok": False, "error": "read_failed"}
    if size > MAX_TRANSFER_BYTES:
        return {"ok": False, "error": "too_large"}
    try:
        with open(target, "r", encoding="utf-8") as f:
            data = json.load(f, parse_constant=reject_json_constant)
    except (json.JSONDecodeError, UnicodeDecodeError, RecursionError, ValueError):
        return {"ok": False, "error": "bad_json"}
    except OSError:
        return {"ok": False, "error": "read_failed"}
    if isinstance(data, list):
        raw_sessions, raw_profiles, raw_history = data, [], []
    elif isinstance(data, dict):
        if "format" in data and data.get("format") != "project-sessions":
            return {"ok": False, "error": "wrong_format"}
        if "version" in data:
            ver = data.get("version")
            if isinstance(ver, bool) or not isinstance(ver, (int, float)):
                return {"ok": False, "error": "wrong_format"}
            if ver > EXPORT_VERSION:
                return {"ok": False, "error": "newer_version"}
        if not isinstance(data.get("sessions"), list):
            return {"ok": False, "error": "wrong_format"}
        raw_sessions = data["sessions"]
        raw_profiles = data.get("profiles") if isinstance(data.get("profiles"), list) else []
        raw_history = data.get("history") if isinstance(data.get("history"), list) else []
    else:
        return {"ok": False, "error": "wrong_format"}
    if len(raw_sessions) > MAX_SESSIONS:
        return {"ok": False, "error": "too_many"}
    report = {"sessions": 0, "skippedSessions": 0, "skippedItems": 0, "issues": []}
    sessions, ids = [], set()
    for i, raw in enumerate(raw_sessions):
        sess = sanitize_session_import(raw, i, report)
        if not sess:
            continue
        if sess["id"] in ids:
            sess["id"] = f"imp-{int(time.time() * 1000)}-{i}-{secrets_token()}"
        ids.add(sess["id"])
        sessions.append(sess)
    profiles = sanitize_profiles(raw_profiles)
    history = sanitize_history(raw_history)
    return {
        "ok": True,
        "sessions": sessions,
        "profiles": profiles,
        "history": history,
        "report": report,
    }


def expand_path(raw):
    if not isinstance(raw, str):
        return None
    s = raw.strip()
    if not s or len(s) > 1024 or any(c in s for c in "\x00\r\n"):
        return None
    s = os.path.expanduser(s)
    if not os.path.isabs(s):
        return None
    return os.path.normpath(s)


def atomic_write(path, text, mode=0o600):
    parent = os.path.dirname(path) or "."
    os.makedirs(parent, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".ps-tmp-", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def cmd_export(path, payload):
    target = expand_path(path)
    if target is None:
        return {"ok": False, "error": "bad_path"}
    if not isinstance(payload, dict):
        return {"ok": False, "error": "bad_payload"}
    try:
        if os.path.isdir(target):
            return {"ok": False, "error": "is_dir"}
        overwrite = payload.get("overwrite") is True
        if os.path.exists(target) and not overwrite:
            return {"ok": False, "error": "exists"}
    except OSError:
        return {"ok": False, "error": "write_failed"}
    sessions = payload.get("sessions") if isinstance(payload.get("sessions"), list) else []
    if len(sessions) > MAX_SESSIONS:
        return {"ok": False, "error": "too_many"}
    profiles = sanitize_profiles(payload.get("profiles"))
    history = sanitize_history(payload.get("history"))
    doc = {
        "format": "project-sessions",
        "version": EXPORT_VERSION,
        "exportedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "sessions": sessions,
        "profiles": profiles,
        "history": history,
    }
    try:
        text = json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
        size = len(text.encode("utf-8"))
    except (TypeError, ValueError, UnicodeError):
        return {"ok": False, "error": "bad_payload"}
    if size > MAX_TRANSFER_BYTES:
        return {"ok": False, "error": "too_large"}
    try:
        atomic_write(target, text, 0o600)
    except (OSError, UnicodeError):
        return {"ok": False, "error": "write_failed"}
    return {
        "ok": True,
        "path": os.path.abspath(target),
        "sessions": len(doc["sessions"]),
        "profiles": len(doc["profiles"]),
        "history": len(doc["history"]),
    }


# ---------------------------------------------------------------- history file

def valid_data_dir(raw):
    if not isinstance(raw, str) or not raw or len(raw) > 1024:
        return None
    if any(c in raw for c in "\x00\r\n") or not os.path.isabs(raw):
        return None
    return os.path.normpath(raw)


def history_path(data_dir):
    return os.path.join(data_dir, "history.json")


def cmd_history_read(data_dir):
    d = valid_data_dir(data_dir)
    if d is None:
        return []
    path = history_path(d)
    try:
        if not os.path.isfile(path) or os.path.getsize(path) > MAX_FILE_BYTES:
            return []
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f, parse_constant=reject_json_constant)
    except Exception:
        return []
    if isinstance(data, dict):
        data = data.get("entries")
    return sanitize_history(data)


def cmd_history_write(data_dir, payload):
    d = valid_data_dir(data_dir)
    if d is None:
        return {"ok": False, "error": "bad_path"}
    if isinstance(payload, dict):
        entries = payload.get("entries")
    elif isinstance(payload, list):
        entries = payload
    else:
        entries = None
    if not isinstance(entries, list):
        return {"ok": False, "error": "bad_payload"}
    clean = sanitize_history(entries)
    try:
        text = json.dumps({"entries": clean}, ensure_ascii=False) + "\n"
    except (TypeError, ValueError, UnicodeError):
        return {"ok": False, "error": "bad_payload"}
    try:
        os.makedirs(d, mode=0o700, exist_ok=True)
        atomic_write(history_path(d), text, 0o600)
    except (OSError, UnicodeError):
        return {"ok": False, "error": "write_failed"}
    return {"ok": True, "count": len(clean)}


def cmd_backup_sessions(data_dir, payload):
    d = valid_data_dir(data_dir)
    if d is None:
        return {"ok": False, "error": "bad_path"}
    sessions = payload.get("sessions") if isinstance(payload, dict) else payload
    if not isinstance(sessions, list):
        return {"ok": False, "error": "bad_payload"}
    try:
        text = json.dumps(sessions, ensure_ascii=False) + "\n"
        size = len(text.encode("utf-8"))
    except (TypeError, ValueError, UnicodeError):
        return {"ok": False, "error": "bad_payload"}
    if size > MAX_STDIN_BYTES:
        return {"ok": False, "error": "too_large"}
    try:
        os.makedirs(d, mode=0o700, exist_ok=True)
        atomic_write(os.path.join(d, "sessions.backup.json"), text, 0o600)
    except (OSError, UnicodeError):
        return {"ok": False, "error": "write_failed"}
    return {"ok": True, "count": len(sessions), "path": os.path.join(d, "sessions.backup.json")}


# ---------------------------------------------------------------- entry point

def run(argv):
    if len(argv) < 2:
        return emit({"ok": False, "error": "bad_command"})
    cmd = argv[1]
    if cmd == "plan":
        emit(cmd_plan(read_stdin_json()))
    elif cmd == "import":
        emit(cmd_import(argv[2] if len(argv) > 2 else ""))
    elif cmd == "export":
        emit(cmd_export(argv[2] if len(argv) > 2 else "", read_stdin_json()))
    elif cmd == "history_read":
        emit(cmd_history_read(argv[2] if len(argv) > 2 else ""))
    elif cmd == "history_write":
        emit(cmd_history_write(argv[2] if len(argv) > 2 else "", read_stdin_json()))
    elif cmd == "backup_sessions":
        emit(cmd_backup_sessions(argv[2] if len(argv) > 2 else "", read_stdin_json()))
    else:
        emit({"ok": False, "error": "bad_command"})


if __name__ == "__main__":
    try:
        run(sys.argv)
    except Exception as exc:  # keep stderr free of commands and paths
        sys.stderr.write(f"helper error: {type(exc).__name__}\n")
        print(json.dumps({"ok": False, "error": "internal"}))
        sys.exit(0)
