import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.sdk

PluginMain {
    id: root

    property var sessions: []
    property point clickAt: Qt.point(-1, -1)   // bar icon position
    property var clickScreen: null
    property var opened: ({})      // id -> windows the session opened
    property string busy: ""       // id of the session being opened
    property var queue: []
    property var before: []
    property bool launching: false

    Component.onCompleted: {
        const list = copy(plugin.setting("sessions", []));
        sessions = list.filter(s => !/^(Projeto|Área \d+)$/.test(s.name));
        list.filter(s => sessions.indexOf(s) < 0).forEach(s => { s.name = nextName(); sessions = sessions.concat([s]); });
        save(sessions);
    }

    function opt(key, fallback) { return plugin.setting(key, fallback); }
    function nextName() {
        const n = sessions.map(s => /(\d+)$/.exec(s.name)).filter(m => m).map(m => Number(m[1]));
        return opt("defaultName", "Save") + " " + (Math.max(0, ...n) + 1);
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
            before = Array.from(ToplevelManager.toplevels.values);
            queue = s.items.filter(x => x.cmd.trim() && !(opt("skipOpen", true) && x.key && have.indexOf(x.key) >= 0)).sort((a, b) => a.ws - b.ws);
            launching = false;
            step.interval = 50;
            step.restart();
        });
    }

    // read the open windows and how to resume each
    function scan(done) {
        const wins = plugin.compositor ? plugin.compositor.windows : [];
        const skip = String(opt("exclude", "")).toLowerCase().split(",").map(x => x.trim());
        const list = wins.filter(w => w.workspace >= 0 && skip.indexOf(w.appId.toLowerCase()) < 0).map(w => {
            const e = DesktopEntries.heuristicLookup(w.appId);
            return { app: w.appId, title: w.title, ws: w.workspace + 1, cmd: e ? e.command.map(quote).join(" ") : w.appId };
        });
        const started = plugin.exec(["python3", plugin.path + "/capture.py", JSON.stringify(list), JSON.stringify({ browser: opt("browserPage", true), terminal: opt("terminalCommand", true), nvim: opt("nvimFiles", true) })], (code, out, err) => {
            if (code !== 0) {
                busy = "";
                plugin.log.error(err);
                plugin.notify("Project Sessions", "Could not read the windows. Check the plugin log.");
                return;
            }
            done(JSON.parse(out));
        });
        if (!started) {
            busy = "";
            plugin.notify("Project Sessions", "Turn on the exec and compositor permissions.");
        }
    }

    // switch workspace, start the app, wait for its window
    Timer {
        id: step
        onTriggered: {
            if (!root.queue.length) return root.finish();
            const item = root.queue[0];
            if (!root.launching) {
                if (plugin.compositor) plugin.compositor.focusWorkspace(item.ws - 1);
                interval = 400;
            } else {
                Quickshell.execDetached(["sh", "-c", item.cmd]);
                root.queue = root.queue.slice(1);
                interval = Number(opt("delay", 2.5)) * 1000;
            }
            root.launching = !root.launching;
            restart();
        }
    }

    function finish() {
        const map = Object.assign({}, opened);
        const fresh = Array.from(ToplevelManager.toplevels.values).filter(t => before.indexOf(t) < 0);
        map[busy] = (map[busy] || []).concat(fresh);
        opened = map;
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
    // only = workspace number, 0 saves all
    function capture(name, id, only) {
        scan(items => {
            const chosen = only ? items.filter(x => x.ws === only) : items;
            if (!chosen.length) {
                plugin.notify("Project Sessions", "There is nothing open to save here.");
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
