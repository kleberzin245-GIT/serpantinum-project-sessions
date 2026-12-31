import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.sdk

PluginMain {
    id: root

    property var sessions: []
        property var opened: ({})      // id -> windows the session opened
    property string busy: ""       // id of the session being opened
    property var queue: []
    property bool launching: false

    Component.onCompleted: sessions = copy(plugin.setting("sessions", []))

    function opt(key, fallback) { return plugin.setting(key, fallback); }
    function nextName() {
        const n = sessions.map(s => /(\d+)$/.exec(s.name)).filter(m => m).map(m => Number(m[1]));
        return opt("defaultName", plugin.t("save_name")) + " " + (Math.max(0, ...n) + 1);
    }
    // icon of the app with the most windows in the save
    function icon(s) {
        const count = {};
        let best = "";
        s.items.forEach(i => {
            const app = i.app || i.cmd.split(" ")[0].split("/").pop().replace(/'/g, "");
            count[app] = (count[app] || 0) + 1;
            if (!best || count[app] > count[best]) best = app;
        });
        const e = DesktopEntries.heuristicLookup(best);
        return Quickshell.iconPath(e ? e.icon : best, "application-x-executable");
    }

    function copy(v) { return JSON.parse(JSON.stringify(v || [])); }
    function save(list) {
        sessions = copy(list);
        plugin.setSetting("sessions", sessions);
    }
    function upsert(s) {
        const list = copy(sessions);
        const i = list.findIndex(x => x.id === s.id);
        if (i < 0) list.push(s); else list[i] = s;
        save(list);
    }
    function remove(id) { save(sessions.filter(x => x.id !== id)); }
    function isOpen(id) {
        const now = ToplevelManager.toplevels.values;
        return (opened[id] || []).some(t => now.indexOf(t) >= 0);
    }

    function open(id) {
        const s = sessions.find(x => x.id === id);
        if (!s || busy) return;
        busy = id;
        scan(now => {
            // do not duplicate what is already open
            const have = now.map(x => x.key);
            claimed = [];
            current = null;
            queue = s.items.filter(x => x.cmd.trim() && !(opt("skipOpen", true) && x.key && have.indexOf(x.key) >= 0)).sort((a, b) => a.ws - b.ws);
            launching = false;
            step.interval = 50;
            step.restart();
        });
    }

    // read the open windows and how to resume each
    function scan(done) {
        if (!plugin.compositor) {
            busy = "";
            plugin.notify(plugin.t("title"), plugin.t("need_permissions"));
            return;
        }
        const wins = plugin.compositor.windows;
        const skip = String(opt("exclude", "")).toLowerCase().split(",").map(x => x.trim());
        const list = wins.filter(w => w.workspace >= 0 && skip.indexOf(w.appId.toLowerCase()) < 0).map(w => {
            const e = DesktopEntries.heuristicLookup(w.appId);
            return { app: w.appId, title: w.title, ws: w.workspace + 1, cmd: e ? e.command.map(quote).join(" ") : quote(w.appId) };
        });
        const started = plugin.exec(["python3", plugin.path + "/capture.py", JSON.stringify(list), JSON.stringify({ browser: opt("browserPage", true), terminal: opt("terminalCommand", true), nvim: opt("nvimFiles", true) })], (code, out, err) => {
            if (code !== 0) {
                busy = "";
                plugin.log.error(err);
                plugin.notify(plugin.t("title"), plugin.t("read_failed"));
                return;
            }
            done(JSON.parse(out));
        });
        if (!started) {
            busy = "";
            plugin.notify(plugin.t("title"), plugin.t("need_permissions"));
        }
    }

    property var claimed: []      // windows of the save being opened
    property var seen: []         // windows that existed before the current app
    property var current: null
    property double deadline: 0

    function appOf(item) {
        return String(item.app || item.cmd.split(" ")[0].split("/").pop().replace(/'/g, "")).toLowerCase();
    }
    function stop() { queue = []; current = null; step.stop(); finish(); }

    // switch workspace, start the app, wait for a new window with its app id
    Timer {
        id: step
        onTriggered: {
            if (!plugin.permissions.has("exec")) return root.stop();
            if (root.current) {
                const app = root.appOf(root.current);
                const win = Array.from(ToplevelManager.toplevels.values).find(t =>
                    root.seen.indexOf(t) < 0 && root.claimed.indexOf(t) < 0 && String(t.appId).toLowerCase() === app);
                if (!win && Date.now() < root.deadline) { interval = 200; return restart(); }
                if (win) root.claimed = root.claimed.concat([win]);
                root.current = null;
                root.queue = root.queue.slice(1);
                interval = 100;
                return restart();
            }
            if (!root.queue.length) return root.finish();
            const item = root.queue[0];
            if (!root.launching) {
                if (plugin.compositor) plugin.compositor.focusWorkspace(item.ws - 1);
                interval = 400;
            } else {
                root.seen = Array.from(ToplevelManager.toplevels.values);
                root.current = item;
                root.deadline = Date.now() + Number(root.opt("timeout", 10)) * 1000;
                Quickshell.execDetached(["sh", "-c", item.cmd]);
                interval = 200;
            }
            root.launching = !root.launching;
            restart();
        }
    }

    function finish() {
        const map = Object.assign({}, opened);
        map[busy] = (map[busy] || []).concat(claimed);
        opened = map;
        claimed = [];
        busy = "";
    }

    function close(id) {
        const now = ToplevelManager.toplevels.values;
        (opened[id] || []).filter(t => now.indexOf(t) >= 0).forEach(t => t.close());
        const map = Object.assign({}, opened);
        delete map[id];
        opened = map;
    }

    function quote(a) { return "'" + String(a).replace(/'/g, "'\\''") + "'"; }

    // salva onde você parou; com id, atualiza uma sessão existente
    // only = workspace number, 0 saves all, -1 the current one
    function capture(name, id, only) {
        scan(items => {
            if (only === -1) only = plugin.compositor.activeWorkspace + 1;
            const chosen = only ? items.filter(x => x.ws === only) : items;
            if (!chosen.length) {
                plugin.notify(plugin.t("title"), plugin.t("nothing_open"));
                return;
            }
            upsert({ id: id || String(Date.now()), name: name.trim() || nextName(), only: only || 0, items: chosen });
        });
    }

    function byName(name) { return sessions.find(x => x.name.toLowerCase() === name.toLowerCase()); }

    Ipc {
        function open(name: string) { const s = root.byName(name); if (s) root.open(s.id); }
        function close(name: string) { const s = root.byName(name); if (s) root.close(s.id); }
        function list(): string { return root.sessions.map(s => s.name).join("\n"); }
    }
}
