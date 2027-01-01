import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.sdk

PluginMain {
    id: root

    readonly property string helperPath: plugin.path + "/helper.py"
    readonly property int maxCmdLength: 4096
    readonly property int maxSessions: 300
    readonly property int historyLimit: 100

    property var sessions: []
    property var profiles: []
    property var history: []
    property var opened: ({})          // session id -> toplevels opened by resume
    property string busy: ""           // session id being restored
    property string busyName: ""
    property bool capturing: false
    property bool importing: false
    property bool exporting: false
    property bool autoSaveOn: false
    property bool autoSaveBusy: false
    property bool ready: false
    property int settingsRev: 0
    property string settingsError: ""
    property bool settingsBlocked: false
    property var lastFeedback: ({ kind: "", text: "", ts: 0 })
    property var inspections: ({})

    // restore state
    property var queue: []
    property var current: null
    property var seen: []
    property var claimed: []
    property double deadline: 0
    property string stepPhase: ""
    property int progressTotal: 0
    property int progressDone: 0
    property int resumeOpened: 0
    property int resumeSkipped: 0
    property var resumeFailures: []
    property string resumeSessionId: ""
    property string resumeSessionName: ""
    property double resumeStartedAt: 0
    property int restoreGeneration: 0

    Component.onCompleted: {
        syncSettings();
        loadHistory();
        ready = true;
    }

    Connections {
        target: root.plugin
        ignoreUnknownSignals: true
        function onSettingsDataChanged() { root.syncSettings(); }
    }

    function opt(key, fallback) { return plugin.setting(key, fallback); }
    function hasPerm(p) { return !!(plugin.permissions && plugin.permissions.has(p)); }
    function canRestore() { return hasPerm("exec") && hasPerm("compositor") && !!plugin.compositor; }
    function syncSettings() {
        autoSaveOn = plugin.setting("autoSave", false) === true;
        reloadLists();
    }
    function setAutoSave(v) {
        if (settingsBlocked) { setFeedback("error", settingsError); return; }
        if (!reloadLists()) return;
        autoSaveOn = v === true;
        plugin.setSetting("autoSave", autoSaveOn);
    }
    function tf(key, args) {
        let s = plugin.t(key, key);
        if (args) for (let k in args) s = s.split("{" + k + "}").join(String(args[k]));
        return s;
    }
    function reasonText(reason) {
        return plugin.t("reason_" + reason, plugin.t("reason_unknown", "failed"));
    }
    function setFeedback(kind, text) {
        lastFeedback = { kind: kind, text: text, ts: Date.now() };
    }
    function shortErr(text) {
        const line = String(text || "").split("\n")[0];
        return line.length > 160 ? line.slice(0, 160) : line;
    }

    // ------------------------------------------------------------ sanitizing

    function clone(v) {
        if (v === undefined) return undefined;
        try { return JSON.parse(JSON.stringify(v)); } catch (e) { return null; }
    }
    // plugin.setting() is not guaranteed to hand back a real Array (some
    // backends return array-like objects), so every list built from settings
    // or helper output goes through this helper instead of Array.isArray.
    function asArray(v) {
        if (v === undefined || v === null) return [];
        if (typeof v === "string" || typeof v === "number" || typeof v === "boolean") return [];
        if (Array.isArray(v)) return v;
        const n = Number(v.length);
        if (isFinite(n) && n > 0) {
            const out = [];
            for (let i = 0; i < n; i++) out.push(v[i]);
            return out;
        }
        return [];
    }
    function isList(v) {
        if (Array.isArray(v)) return true;
        return v !== null && typeof v === "object" && typeof v.length === "number";
    }
    function copyList(v) { return asArray(v).map(function(x) { const c = clone(x); return c === null ? x : c; }); }
    function cleanLabel(v, max) {
        if (v === undefined || v === null) return "";
        const s = String(v).replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim();
        return s.length > max ? s.slice(0, max) : s;
    }
    function cleanRaw(v, max) {
        if (v === undefined || v === null) return "";
        const s = String(v).replace(/[\u0000-\u001f\u007f]+/g, " ").trim();
        return s.length > max ? "" : s;
    }
    function cleanName(v) { return cleanLabel(v, 80); }
    function cleanCmd(v) { return cleanRaw(v, maxCmdLength); }
    function cleanKey(v) { return cleanRaw(v, 512); }
    function cleanApp(v) { return cleanLabel(v, 64); }
    function cleanId(v) {
        if (typeof v !== "string") return "";
        const s = v.trim();
        return /^[A-Za-z0-9_.-]{1,64}$/.test(s) ? s : "";
    }
    function isTs(v) { return typeof v === "number" && isFinite(v) && v > 0; }
    function normOnly(v) {
        const n = Number(v);
        if (!isFinite(n) || n < 0) return 0;
        return Math.min(99, Math.round(n));
    }
    function appFromCmd(cmd) {
        const m = /^(?:"([^"]*)"|'([^']*)'|(\S+))/.exec(String(cmd || "").trim());
        const token = m ? (m[1] || m[2] || m[3] || "") : "";
        const base = token.split("/").pop().replace(/^["']|["']$/g, "");
        return cleanApp(base);
    }
    function exeBase(p) {
        const parts = String(p || "").split("/");
        return parts[parts.length - 1].toLowerCase();
    }
    function freshId(used) {
        const base = String(Date.now());
        let id = base, n = 1;
        const taken = x => root.sessions.some(s => s.id === x) || (used && used[x]);
        while (taken(id)) {
            n += 1;
            id = base + "-" + n;
        }
        if (used) used[id] = true;
        return id;
    }

    function normalizeSessions(raw) {
        const list = asArray(raw);
        const out = [];
        const ids = {};
        list.forEach((s, idx) => {
            if (!s || typeof s !== "object") return;
            const items = [];
            const itemList = asArray(s.items);
            if (itemList.length) {
                itemList.forEach(it => {
                    if (!it || typeof it !== "object") return;
                    const cmd = cleanCmd(it.cmd);
                    if (!cmd) return;
                    let ws = Math.round(Number(it.ws));
                    if (!isFinite(ws)) ws = 1;
                    ws = Math.max(1, Math.min(99, ws));
                    items.push({
                        cmd: cmd,
                        ws: ws,
                        key: cleanKey(it.key),
                        app: cleanApp(it.app) || appFromCmd(cmd)
                    });
                });
            }
            if (!items.length) return;
            let id = cleanId(s.id);
            if (!id || ids[id]) {
                id = String(Date.now()) + "-" + (idx + 1);
                let bump = 1;
                while (ids[id]) { bump += 1; id = String(Date.now()) + "-" + (idx + 1) + "-" + bump; }
            }
            ids[id] = true;
            const sess = {
                id: id,
                name: cleanName(s.name) || (cleanName(opt("defaultName", plugin.t("save_name", "Save"))) || "Save") + " " + (out.length + 1),
                only: normOnly(s.only),
                items: items
            };
            const prof = cleanId(s.profile);
            if (prof) sess.profile = prof;
            if (s.auto === true) sess.auto = true;
            if (isTs(s.createdAt)) sess.createdAt = s.createdAt;
            if (isTs(s.updatedAt)) sess.updatedAt = s.updatedAt;
            if (isTs(s.lastUsedAt)) sess.lastUsedAt = s.lastUsedAt;
            out.push(sess);
        });
        return out;
    }

    function normalizeProfiles(raw) {
        const list = asArray(raw);
        const out = [], ids = {}, names = {};
        for (let i = 0; i < list.length && out.length < 50; i++) {
            const p = list[i];
            if (!p || typeof p !== "object") continue;
            const name = cleanLabel(p.name, 40);
            if (!name) continue;
            const low = name.toLowerCase();
            if (names[low]) continue;
            let id = cleanId(p.id);
            if (!id || ids[id]) id = "p-" + String(Date.now()) + "-" + i;
            while (ids[id]) id = id + "x";
            ids[id] = true;
            names[low] = true;
            out.push({ id: id, name: name });
        }
        return out;
    }

    function parseListValue(raw, key) {
        if (raw === undefined || raw === null)
            return { ok: false, error: key + "_null" };
        let v = raw;
        if (typeof v === "string") {
            try { v = JSON.parse(v); }
            catch (e) { return { ok: false, error: key + "_invalid_json" }; }
        }
        if (v === undefined || v === null)
            return { ok: false, error: key + "_null" };
        if (Array.isArray(v))
            return { ok: true, value: v };
        if (typeof v === "object") {
            const n = v.length;
            if (typeof n === "number" && isFinite(n) && n >= 0) {
                const out = [];
                for (let i = 0; i < n; i++) out.push(v[i]);
                return { ok: true, value: out };
            }
        }
        return { ok: false, error: key + "_not_list" };
    }

    function reloadLists() {
        const rs = parseListValue(plugin.setting("sessions", []), "sessions");
        const rp = parseListValue(plugin.setting("profiles", []), "profiles");
        if (!rs.ok || !rp.ok) {
            settingsBlocked = true;
            settingsError = rs.ok ? plugin.t("settings_profiles_invalid") : plugin.t("settings_sessions_invalid");
            setFeedback("error", settingsError);
            return false;
        }
        sessions = normalizeSessions(rs.value);
        profiles = normalizeProfiles(rp.value);
        settingsBlocked = false;
        settingsError = "";
        settingsRev++;
        return true;
    }

    function backupSessions(oldList, cb) {
        if (!plugin.dataDir) { cb(false, "no_data_dir"); return; }
        const job = plugin.run(["python3", helperPath, "backup_sessions", plugin.dataDir], {
            input: JSON.stringify({ sessions: oldList }),
            timeout: 10000,
            onExit: (code, out) => {
                let res = null;
                try { res = JSON.parse(out); } catch (e) { res = null; }
                if (code === 0 && res && res.ok) cb(true, res);
                else cb(false, res && res.error ? res.error : "backup_failed");
            }
        });
        if (!job) cb(false, "no_perm");
    }

    function save(list, allowedRemovals, cb) {
        if (settingsBlocked) { setFeedback("error", settingsError); if (cb) cb(false, "blocked"); return false; }
        if (!reloadLists()) { if (cb) cb(false, "settings_invalid"); return false; }
        if (list === undefined || list === null) { setFeedback("error", plugin.t("write_failed")); if (cb) cb(false, "invalid"); return false; }
        const allowed = allowedRemovals || [];
        const old = sessions;
        const next = normalizeSessions(copyList(list));
        if (next.length > maxSessions && next.length > old.length) {
            setFeedback("error", tf("session_limit_reached", { n: maxSessions }));
            if (cb) cb(false, "too_many_sessions");
            return false;
        }
        const removed = old.filter(s => next.every(n => n.id !== s.id));
        const unexpected = removed.filter(s => allowed.indexOf(s.id) < 0);
        if (unexpected.length > 0) {
            setFeedback("error", plugin.t("refused_remove_sessions"));
            if (cb) cb(false, "would_remove");
            return false;
        }
        const finish = () => {
            sessions = next;
            plugin.setSetting("sessions", sessions);
            if (cb) cb(true);
        };
        if (removed.length === 0) {
            finish();
            return true;
        }
        backupSessions(old, (ok, err) => {
            if (!ok) {
                setFeedback("error", plugin.t("session_backup_failed"));
                if (cb) cb(false, err || "backup_failed");
                return false;
            }
            if (!reloadLists()) { if (cb) cb(false, "settings_invalid"); return false; }
            if (JSON.stringify(sessions) !== JSON.stringify(old)) {
                setFeedback("error", plugin.t("settings_changed_during_write"));
                if (cb) cb(false, "conflict");
                return false;
            }
            finish();
            return true;
        });
        return true;
    }

    function saveProfiles(list, cb) {
        if (settingsBlocked) { setFeedback("error", settingsError); if (cb) cb(false, "blocked"); return false; }
        if (!reloadLists()) { if (cb) cb(false, "settings_invalid"); return false; }
        if (list === undefined || list === null) { setFeedback("error", plugin.t("write_failed")); if (cb) cb(false, "invalid"); return false; }
        profiles = normalizeProfiles(copyList(list));
        plugin.setSetting("profiles", profiles);
        if (cb) cb(true);
        return true;
    }
    function nameTaken(name, excludeId) {
        const low = String(name || "").toLowerCase();
        return sessions.some(s => s.id !== excludeId && s.name.toLowerCase() === low);
    }
    function uniqueName(base, excludeId, usedNames) {
        let name = cleanName(base) || (cleanName(opt("defaultName", plugin.t("save_name", "Save"))) || "Save");
        const free = n => {
            const low = n.toLowerCase();
            if (sessions.some(s => s.id !== excludeId && s.name.toLowerCase() === low)) return false;
            if (usedNames && usedNames[low]) return false;
            return true;
        };
        if (free(name)) {
            if (usedNames) usedNames[name.toLowerCase()] = true;
            return name;
        }
        for (let n = 2; n < 1000; n++) {
            const candidate = (name + " " + n).slice(0, 80);
            if (free(candidate)) {
                if (usedNames) usedNames[candidate.toLowerCase()] = true;
                return candidate;
            }
        }
        const fallback = (name + " " + Date.now()).slice(0, 80);
        if (usedNames) usedNames[fallback.toLowerCase()] = true;
        return fallback;
    }
    function nextName() {
        const base = cleanName(opt("defaultName", plugin.t("save_name", "Save"))) || "Save";
        const nums = sessions.map(s => {
            const m = new RegExp("^" + base.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + " (\\d+)$").exec(s.name);
            return m ? Number(m[1]) : 0;
        });
        let n = Math.max(0, ...nums) + 1;
        while (nameTaken(base + " " + n, "")) n += 1;
        return base + " " + n;
    }

    // ------------------------------------------------------------ icons & stats

    function appIcon(app) {
        let name = String(app || "");
        let entry = null;
        try { entry = name ? DesktopEntries.heuristicLookup(name) : null; } catch (e) { entry = null; }
        const key = entry && entry.icon ? entry.icon : (name || "application-x-executable");
        return Quickshell.iconPath(key, "application-x-executable");
    }
    function icon(s) {
        if (!s || !s.items || typeof s.items.length !== "number") return appIcon("");
        const count = {};
        let best = "";
        for (let i = 0; i < s.items.length; i++) {
            const it = s.items[i] || {};
            const app = it.app || appFromCmd(it.cmd) || "app";
            count[app] = (count[app] || 0) + 1;
            if (!best || count[app] > count[best]) best = app;
        }
        return appIcon(best);
    }
    function recency(s) {
        return Number(s.lastUsedAt || s.updatedAt || s.createdAt || 0);
    }
    function quickResumeSession() {
        const regular = sessions.filter(s => !s.auto && s.items && s.items.length);
        const pool = regular.length ? regular : sessions.filter(s => s.items && s.items.length);
        if (!pool.length) return null;
        return pool.slice().sort((a, b) => recency(b) - recency(a))[0];
    }
    function profileName(id) {
        const p = profiles.find(x => x.id === id);
        return p ? p.name : "";
    }
    function sessionSig(s) {
        if (!s) return "";
        return s.id + "|" + (s.updatedAt || 0) + "|" + (s.items || []).map(i => i.ws + ":" + i.cmd).join("\u0001");
    }

    // ------------------------------------------------------------ capture

    function byName(name) {
        const low = String(name || "").toLowerCase();
        return sessions.find(x => x.name.toLowerCase() === low);
    }

    function scan(done, fail, silent) {
        if (!plugin.compositor || !hasPerm("exec")) {
            if (!silent) plugin.notify(plugin.t("title"), plugin.t("need_permissions"));
            if (fail) fail("permission");
            return false;
        }
        const wins = plugin.compositor.windows || [];
        const skip = String(opt("exclude", "")).toLowerCase().split(",").map(x => x.trim()).filter(x => x !== "");
        const list = wins.filter(w => w && w.workspace >= 0 && skip.indexOf(String(w.appId || "").toLowerCase()) < 0).map(w => {
            let e = null;
            try { e = DesktopEntries.heuristicLookup(w.appId); } catch (err) { e = null; }
            let argv = e && e.command && e.command.length ? Array.from(e.command) : [String(w.appId || "")];
            argv = argv.filter(a => !/^%[fFuUdDnNickvm]$/.test(String(a)));
            if (!argv.length) argv = [String(w.appId || "")];
            return { app: String(w.appId || ""), title: String(w.title || ""), ws: Number(w.workspace) + 1, cmd: argv.map(quote).join(" ") };
        });
        const opts = JSON.stringify({
            browser: opt("browserPage", true) !== false,
            terminal: opt("terminalCommand", true) !== false,
            nvim: opt("nvimFiles", true) !== false
        });
        const started = plugin.exec(["python3", plugin.path + "/capture.py", JSON.stringify(list), opts], (code, out, err) => {
            if (code !== 0) {
                plugin.log.error("capture failed (" + code + "): " + shortErr(err));
                if (!silent) plugin.notify(plugin.t("title"), plugin.t("read_failed"));
                if (fail) fail("capture");
                return;
            }
            let parsed = null;
            try { parsed = JSON.parse(out); } catch (e) { parsed = null; }
            if (!isList(parsed)) {
                plugin.log.error("capture returned invalid data");
                if (!silent) plugin.notify(plugin.t("title"), plugin.t("read_failed"));
                if (fail) fail("parse");
                return;
            }
            done(parsed);
        });
        if (!started) {
            if (!silent) plugin.notify(plugin.t("title"), plugin.t("need_permissions"));
            if (fail) fail("permission");
            return false;
        }
        return true;
    }

    function capture(name, id, only, profile) {
        if (capturing || busy) {
            setFeedback("warn", plugin.t("busy_restore"));
            return false;
        }
        if (!plugin.compositor || !hasPerm("exec")) {
            plugin.notify(plugin.t("title"), plugin.t("need_permissions"));
            setFeedback("error", plugin.t("need_permissions"));
            return false;
        }
        capturing = true;
        const editId = id || "";
        const profileArg = typeof profile === "string" ? profile : "";
        scan(items => {
            let scope = Number(only);
            if (scope === -1) scope = Number(plugin.compositor ? plugin.compositor.activeWorkspace : 0) + 1;
            if (!isFinite(scope) || scope < 0) scope = 0;
            const chosen = scope > 0 ? items.filter(x => Number(x.ws) === scope) : items;
            if (!chosen.length) {
                capturing = false;
                plugin.notify(plugin.t("title"), plugin.t("nothing_open"));
                setFeedback("warn", plugin.t("nothing_open"));
                return;
            }
            if (!reloadLists()) {
                capturing = false;
                setFeedback("error", settingsError);
                return;
            }
            const existing = editId ? sessions.find(x => x.id === editId) : null;
            const baseName = cleanName(name) || (existing ? existing.name : nextName());
            const finalName = uniqueName(baseName, existing ? existing.id : "");
            const now = Date.now();
            const s = {
                id: existing ? existing.id : freshId(),
                name: finalName,
                only: scope > 0 ? Math.min(99, Math.round(scope)) : 0,
                items: chosen
            };
            if (existing && existing.profile) s.profile = existing.profile;
            else if (!existing && profileArg && profiles.some(p => p.id === profileArg)) s.profile = profileArg;
            if (existing && isTs(existing.createdAt)) s.createdAt = existing.createdAt; else s.createdAt = now;
            if (existing && existing.auto === true) s.auto = true;
            if (existing && isTs(existing.lastUsedAt)) s.lastUsedAt = existing.lastUsedAt;
            s.updatedAt = now;
            if (!existing) s.lastUsedAt = now;
            const list = copyList(sessions);
            const i = list.findIndex(x => x.id === s.id);
            if (i < 0) list.push(s); else list[i] = s;
            save(list, [], (ok) => {
                if (!ok) { capturing = false; setFeedback("error", plugin.t("write_failed")); return; }
                capturing = false;
                setFeedback("ok", tf(existing ? "updated_feedback" : "saved_feedback", { name: s.name, n: s.items.length }));
                appendHistory({
                    kind: existing ? "update" : "capture",
                    sessionId: s.id,
                    name: s.name,
                    ok: true,
                    opened: s.items.length,
                    failed: 0,
                    skipped: 0
                });
            });
        }, () => {
            capturing = false;
            setFeedback("error", plugin.t("read_failed"));
        }, false);
        return true;
    }

    // ------------------------------------------------------------ profiles

    function addProfile(name) {
        if (!reloadLists()) return { ok: false, code: "settings_invalid" };
        const n = cleanLabel(name, 40);
        if (!n) return { ok: false, code: "empty" };
        if (profiles.length >= 50) return { ok: false, code: "limit" };
        if (profiles.some(p => p.name.toLowerCase() === n.toLowerCase())) return { ok: false, code: "taken" };
        const p = { id: "p-" + String(Date.now()) + "-" + Math.floor(Math.random() * 1000), name: n };
        if (!saveProfiles(profiles.concat([p]))) return { ok: false, code: "write_failed" };
        return { ok: true, id: p.id };
    }
    function renameProfile(id, name) {
        if (!reloadLists()) return { ok: false, code: "settings_invalid" };
        const n = cleanLabel(name, 40);
        const p = profiles.find(x => x.id === id);
        if (!p) return { ok: false, code: "missing" };
        if (!n) return { ok: false, code: "empty" };
        if (profiles.some(x => x.id !== id && x.name.toLowerCase() === n.toLowerCase())) return { ok: false, code: "taken" };
        const list = copyList(profiles).map(x => x.id === id ? { id: x.id, name: n } : x);
        if (!saveProfiles(list)) return { ok: false, code: "write_failed" };
        return { ok: true };
    }
    function removeProfile(id) {
        if (!reloadLists()) { setFeedback("error", settingsError); return; }
        const p = profiles.find(x => x.id === id);
        if (!p) return;
        const nextProfiles = profiles.filter(x => x.id !== id);
        const nextSessions = sessions.map(s => {
            if (s.profile !== id) return s;
            const c = Object.assign({}, s);
            delete c.profile;
            return c;
        });
        const finishProfiles = () => {
            saveProfiles(nextProfiles, (ok) => {
                if (ok) setFeedback("ok", plugin.t("profile_removed"));
                else setFeedback("error", plugin.t("write_failed"));
            });
        };
        if (JSON.stringify(nextSessions) === JSON.stringify(sessions)) {
            finishProfiles();
            return;
        }
        save(nextSessions, [], (ok) => {
            if (!ok) { setFeedback("error", plugin.t("write_failed")); return; }
            finishProfiles();
        });
    }

    // ------------------------------------------------------------ session editing

    function validateItems(items, cb) {
        if (!hasPerm("exec")) { cb({ ok: false, error: "no_perm", results: [] }); return; }
        const payload = JSON.stringify({ items: items.map(it => ({ cmd: it.cmd, app: it.app, key: it.key })) });
        let settled = false;
        const job = plugin.run(["python3", helperPath, "plan"], {
            input: payload,
            timeout: 15000,
            onExit: (code, out, err) => {
                if (settled) return;
                settled = true;
                if (code !== 0) {
                    plugin.log.warn("validation failed (" + code + ")");
                    cb({ ok: false, error: "exec", results: [] });
                    return;
                }
                let res = null;
                try { res = JSON.parse(out); } catch (e) { res = null; }
                if (!res || res.ok !== true || !isList(res.results)) {
                    plugin.log.warn("validation returned invalid data");
                    cb({ ok: false, error: res && res.error ? String(res.error) : "parse", results: [] });
                    return;
                }
                cb({ ok: true, results: res.results });
            }
        });
        if (!job) cb({ ok: false, error: "no_perm", results: [] });
    }

    function saveDraft(draft, cb) {
        if (capturing || busy) { cb({ ok: false, code: "busy" }); return; }
        if (!reloadLists()) { cb({ ok: false, code: "settings_invalid" }); return; }
        if (draft && draft.id && !sessions.some(x => x.id === draft.id)) { cb({ ok: false, code: "session_changed" }); return; }
        const name = cleanName(draft ? draft.name : "");
        if (!name) { cb({ ok: false, code: "name_empty" }); return; }
        const existing = draft && draft.id ? sessions.find(x => x.id === draft.id) : null;
        if (nameTaken(name, existing ? existing.id : "")) { cb({ ok: false, code: "name_taken" }); return; }
        const items = [], srcIndexes = [];
        const rawItems = isList(draft && draft.items) ? asArray(draft.items) : [];
        if (rawItems.length > 100) { cb({ ok: false, code: "too_many_items" }); return; }
        for (let i = 0; i < rawItems.length; i++) {
            const it = rawItems[i] || {};
            const cmd = cleanCmd(it.cmd);
            if (!cmd) continue;
            let ws = Math.round(Number(it.ws));
            if (!isFinite(ws)) ws = 1;
            ws = Math.max(1, Math.min(99, ws));
            const key = cleanKey(it.key);
            // Keep the dedupe key only while the command is unchanged; edited or
            // new commands start with an empty key so they are never skipped wrongly.
            const keepKey = !!existing && !!key && existing.items.some(o => cleanCmd(o.cmd) === cmd && cleanKey(o.key) === key);
            items.push({ cmd: cmd, ws: ws, key: keepKey ? key : "", app: cleanApp(it.app) || appFromCmd(cmd) });
            srcIndexes.push(i);
        }
        if (!items.length) { cb({ ok: false, code: "no_items" }); return; }
        const commit = () => {
            const now = Date.now();
            const s = {
                id: existing ? existing.id : freshId(),
                name: name,
                only: existing ? normOnly(existing.only) : 0,
                items: items
            };
            const prof = cleanId(draft ? draft.profile : "");
            if (prof && profiles.some(p => p.id === prof)) s.profile = prof;
            if (existing && isTs(existing.createdAt)) s.createdAt = existing.createdAt; else s.createdAt = now;
            if (existing && existing.auto === true) s.auto = true;
            if (existing && isTs(existing.lastUsedAt)) s.lastUsedAt = existing.lastUsedAt;
            s.updatedAt = now;
            const list = copyList(sessions);
            const idx = list.findIndex(x => x.id === s.id);
            if (idx < 0) list.push(s); else list[idx] = s;
            save(list, [], (ok) => {
                if (!ok) { cb({ ok: false, code: "write_failed" }); return; }
                setFeedback("ok", tf(existing ? "updated_feedback" : "saved_feedback", { name: s.name, n: s.items.length }));
                appendHistory({
                    kind: existing ? "update" : "capture",
                    sessionId: s.id,
                    name: s.name,
                    ok: true,
                    opened: s.items.length,
                    failed: 0,
                    skipped: 0
                });
                cb({ ok: true, id: s.id, name: s.name });
            });
        };
        validateItems(items, res => {
            if (!res.ok) {
                cb({ ok: false, code: res.error === "no_perm" ? "no_perm" : "validation_failed" });
                return;
            }
            const bad = res.results.find(r => !r.ok && (r.error === "invalid" || r.error === "unsupported"));
            if (bad) {
                const srcIdx = bad.index >= 0 && bad.index < srcIndexes.length ? srcIndexes[bad.index] : -1;
                cb({ ok: false, code: "unsafe_command", index: srcIdx, reason: bad.error, app: bad.app || "" });
                return;
            }
            commit();
        });
    }

    function duplicate(id) {
        if (!reloadLists()) { setFeedback("error", settingsError); return ""; }
        const src = sessions.find(x => x.id === id);
        if (!src) return "";
        const now = Date.now();
        const base = src.name + " " + plugin.t("duplicate_suffix", "copy");
        const s = {
            id: freshId(),
            name: uniqueName(base, ""),
            only: normOnly(src.only),
            items: clone(src.items),
            createdAt: now,
            updatedAt: now,
            lastUsedAt: now
        };
        if (src.profile) s.profile = src.profile;
        const list = copyList(sessions);
        const i = list.findIndex(x => x.id === id);
        if (i >= 0) list.splice(i + 1, 0, s); else list.push(s);
        let wrote = false;
        save(list, [], (ok) => {
            wrote = ok;
            if (ok) setFeedback("ok", tf("duplicated_feedback", { name: s.name }));
            else setFeedback("error", plugin.t("write_failed"));
        });
        return wrote ? s.id : "";
    }

    function remove(id) {
        if (!reloadLists()) { setFeedback("error", settingsError); return; }
        const s = sessions.find(x => x.id === id);
        if (!s) return;
        if (busy === id) stop();
        save(copyList(sessions).filter(x => x.id !== id), [id], (ok) => {
            if (!ok) { setFeedback("error", plugin.t("write_failed")); return; }
            if (opened[id]) {
                const map = Object.assign({}, opened);
                delete map[id];
                opened = map;
            }
            if (inspections[id]) {
                const insp = Object.assign({}, inspections);
                delete insp[id];
                inspections = insp;
            }
            setFeedback("ok", tf("deleted_feedback", { name: s.name }));
        });
    }

    function inspect(id) {
        const s = sessions.find(x => x.id === id);
        if (!s) return;
        const sig = sessionSig(s);
        if (inspections[id] && inspections[id].pending && inspections[id].sig === sig) return;
        const base = { ts: Date.now(), sig: sig, pending: true, results: null, error: "" };
        const next = Object.assign({}, inspections);
        next[id] = base;
        inspections = next;
        validateItems(s.items, res => {
            if (!sessions.some(x => x.id === id)) return;
            const done = Object.assign({}, inspections);
            done[id] = {
                ts: Date.now(),
                sig: sig,
                pending: false,
                results: res.ok ? res.results : null,
                error: res.ok ? "" : String(res.error || "failed")
            };
            inspections = done;
        });
    }

    // ------------------------------------------------------------ history

    function loadHistory() {
        if (!hasPerm("exec") || !plugin.dataDir) { history = []; return; }
        plugin.exec(["python3", helperPath, "history_read", plugin.dataDir], (code, out) => {
            if (code !== 0) { plugin.log.warn("history read failed (" + code + ")"); return; }
            let list = null;
            try { list = JSON.parse(out); } catch (e) { list = null; }
            if (isList(list)) history = asArray(list);
        });
    }
    function persistHistory() {
        if (!hasPerm("exec") || !plugin.dataDir) return;
        plugin.run(["python3", helperPath, "history_write", plugin.dataDir], {
            input: JSON.stringify({ entries: history }),
            timeout: 10000,
            onExit: (code, out) => {
                if (code !== 0) { plugin.log.warn("history write failed (" + code + ")"); return; }
                let res = null;
                try { res = JSON.parse(out); } catch (e) { res = null; }
                if (!res || res.ok !== true) plugin.log.warn("history write rejected: " + String(res && res.error ? res.error : "unknown"));
            }
        });
    }
    function appendHistory(entry) {
        const full = Object.assign({
            id: String(Date.now()) + "-" + Math.floor(Math.random() * 100000),
            ts: Date.now()
        }, entry);
        history = [full].concat(history).slice(0, historyLimit);
        persistHistory();
    }
    function clearHistory() {
        if (!history.length) return;
        history = [];
        persistHistory();
        setFeedback("ok", plugin.t("history_cleared"));
    }

    // ------------------------------------------------------------ auto save

    function itemsSignature(items) {
        return (items || []).map(i => i.ws + "|" + (i.app || "") + "|" + (i.cmd || "")).sort().join("\u0002");
    }
    function autoSave() {
        if (!ready || busy || capturing || autoSaveBusy) return;
        if (settingsBlocked) return;
        if (!plugin.compositor || !hasPerm("exec")) return;
        autoSaveBusy = true;
        scan(items => {
            autoSaveBusy = false;
            if (!items.length) return;
            if (!reloadLists()) {
                plugin.log.warn("auto save skipped: settings invalid");
                return;
            }
            const existing = sessions.find(s => s.auto === true);
            if (existing && itemsSignature(existing.items) === itemsSignature(items)) return;
            const now = Date.now();
            const nameBase = cleanName(opt("autoSaveName", "")) || plugin.t("auto_save_name", "Auto save");
            const s = {
                id: existing ? existing.id : freshId(),
                name: existing ? (cleanName(existing.name) || uniqueName(nameBase, existing.id)) : uniqueName(nameBase, ""),
                only: 0,
                items: items,
                auto: true,
                createdAt: existing && isTs(existing.createdAt) ? existing.createdAt : now,
                updatedAt: now
            };
            if (existing && existing.profile) s.profile = existing.profile;
            if (existing && isTs(existing.lastUsedAt)) s.lastUsedAt = existing.lastUsedAt;
            const list = copyList(sessions);
            const i = list.findIndex(x => x.id === s.id);
            if (i < 0) list.push(s); else list[i] = s;
            save(list, [], (ok) => {
                if (ok) plugin.log.info("auto save updated (" + s.items.length + " items)");
                else plugin.log.warn("auto save write failed");
            });
        }, () => {
            autoSaveBusy = false;
            plugin.log.warn("auto save scan failed");
        }, true);
    }

    Timer {
        id: autoSaveTimer
        interval: {
            void root.settingsRev;
            return Math.max(1, Math.min(360, Number(root.opt("autoSaveInterval", 15)) || 15)) * 60000;
        }
        repeat: true
        running: {
            void root.settingsRev;
            return root.ready && !root.settingsBlocked && root.autoSaveOn && root.hasPerm("exec") && root.hasPerm("compositor") && !!root.plugin.compositor;
        }
        onTriggered: root.autoSave()
    }

    // ------------------------------------------------------------ restore

    function allToplevels() {
        try { return Array.from(ToplevelManager.toplevels.values); } catch (e) { return []; }
    }
    function isOpen(id) {
        const now = allToplevels();
        return (opened[id] || []).some(t => now.indexOf(t) >= 0);
    }
    function restoreTimeoutMs() {
        return Math.max(2, Math.min(60, Number(opt("timeout", 10)) || 10)) * 1000;
    }
    function resetRestoreState() {
        queue = [];
        current = null;
        seen = [];
        claimed = [];
        deadline = 0;
        stepPhase = "";
        progressTotal = 0;
        progressDone = 0;
        resumeOpened = 0;
        resumeSkipped = 0;
        resumeFailures = [];
        resumeSessionId = "";
        resumeSessionName = "";
        resumeStartedAt = 0;
    }
    function abortRestore() {
        restoreGeneration += 1;
        step.stop();
        resetRestoreState();
        busy = "";
        busyName = "";
    }

    function open(id) {
        const s = sessions.find(x => x.id === id);
        if (!s) {
            plugin.notify(plugin.t("title"), plugin.t("session_not_found", "Session not found"));
            return false;
        }
        if (busy) {
            if (busy !== id) plugin.notify(plugin.t("title"), plugin.t("busy_restore"));
            return false;
        }
        if (capturing) {
            setFeedback("warn", plugin.t("busy_restore"));
            return false;
        }
        if (!canRestore()) {
            plugin.notify(plugin.t("title"), plugin.t("need_permissions"));
            setFeedback("error", plugin.t("need_permissions"));
            return false;
        }
        restoreGeneration += 1;
        const gen = restoreGeneration;
        resetRestoreState();
        busy = id;
        busyName = s.name;
        resumeSessionId = id;
        resumeSessionName = s.name;
        resumeStartedAt = Date.now();
        setFeedback("info", tf("opening_progress", { name: s.name, done: 0, total: (s.items || []).length }));

        scan(now => {
            if (gen !== root.restoreGeneration || root.busy !== id) return;
            const have = now.map(x => x.key).filter(k => !!k);
            const cands = [];
            let skipped = 0;
            const raw = isList(s.items) ? asArray(s.items) : [];
            raw.forEach((it, idx) => {
                if (!it || !String(it.cmd || "").trim()) return;
                if (opt("skipOpen", true) !== false && it.key && have.indexOf(it.key) >= 0) { skipped += 1; return; }
                cands.push({ item: it, index: idx });
            });
            cands.sort((a, b) => (Number(a.item.ws) || 1) - (Number(b.item.ws) || 1) || a.index - b.index);
            resumeSkipped = skipped;
            progressTotal = cands.length;
            progressDone = 0;
            if (!cands.length) {
                finishRestore(false);
                return;
            }
            const metas = cands.map(c => ({
                app: cleanApp(c.item.app) || appFromCmd(c.item.cmd),
                ws: Math.max(1, Math.min(99, Math.round(Number(c.item.ws)) || 1))
            }));
            validateItems(cands.map(c => c.item), res => {
                if (gen !== root.restoreGeneration || root.busy !== id) return;
                if (!res.ok) {
                    plugin.log.warn("restore validation failed: " + String(res.error || "unknown"));
                    resumeFailures = metas.map(m => ({ app: m.app, reason: "validation_failed" }));
                    progressDone = metas.length;
                    queue = [];
                    finishRestore(false);
                    return;
                }
                const launchQueue = [];
                const failures = [];
                let doneCount = 0;
                for (let i = 0; i < metas.length; i++) {
                    const r = res.results[i];
                    const meta = metas[i];
                    if (r && r.ok && isList(r.argv) && asArray(r.argv).length) {
                        const appName = String(r.app || meta.app || "").toLowerCase();
                        const exeName = exeBase(r.argv[0]);
                        const names = [];
                        if (appName) names.push(appName);
                        if (exeName && names.indexOf(exeName) < 0) names.push(exeName);
                        launchQueue.push({ argv: r.argv, app: String(r.app || meta.app || ""), ws: meta.ws, match: names });
                    } else {
                        failures.push({ app: meta.app || "app", reason: r && r.error ? String(r.error) : "invalid" });
                        doneCount += 1;
                    }
                }
                resumeFailures = failures;
                progressDone = doneCount;
                queue = launchQueue;
                if (!queue.length) {
                    finishRestore(false);
                    return;
                }
                stepPhase = "";
                step.interval = 30;
                step.restart();
            });
        }, () => {
            if (gen !== root.restoreGeneration || root.busy !== id) return;
            abortRestore();
            setFeedback("error", plugin.t("read_failed"));
        }, false);
        return true;
    }

    function nextRestoreStep() {
        if (!queue.length) { finishRestore(false); return; }
        if (!hasPerm("exec")) {
            const failures = resumeFailures.slice();
            while (queue.length) {
                const q = queue.shift();
                failures.push({ app: q.app || "app", reason: "permission" });
                progressDone += 1;
            }
            resumeFailures = failures;
            finishRestore(false);
            return;
        }
        const item = queue[0];
        if (plugin.compositor && item.ws > 0) {
            try { plugin.compositor.focusWorkspace(item.ws - 1); } catch (e) { plugin.log.warn("focus workspace failed"); }
        }
        stepPhase = "before";
        step.interval = 350;
        step.restart();
    }

    Timer {
        id: step
        onTriggered: {
            if (!root.busy) return;
            if (root.stepPhase === "") {
                root.nextRestoreStep();
                return;
            }
            if (root.stepPhase === "before") {
                if (!root.queue.length) { root.finishRestore(false); return; }
                const item = root.queue[0];
                root.seen = root.allToplevels();
                root.deadline = Date.now() + root.restoreTimeoutMs();
                root.current = item;
                try {
                    Quickshell.execDetached(item.argv);
                } catch (err) {
                    root.plugin.log.warn("launch failed for " + item.app);
                    root.resumeFailures = root.resumeFailures.concat([{ app: item.app, reason: "launch_failed" }]);
                    root.progressDone += 1;
                    root.queue = root.queue.slice(1);
                    root.current = null;
                    root.stepPhase = "";
                    step.interval = 30;
                    step.restart();
                    return;
                }
                root.stepPhase = "wait";
                step.interval = 200;
                step.restart();
                return;
            }
            if (root.stepPhase === "wait") {
                const item = root.queue[0];
                if (!item) { root.stepPhase = ""; step.interval = 30; step.restart(); return; }
                const names = item.match && item.match.length ? item.match : [String(item.app || "").toLowerCase()];
                const win = root.allToplevels().find(t =>
                    root.seen.indexOf(t) < 0 && root.claimed.indexOf(t) < 0 &&
                    names.indexOf(String(t.appId || "").toLowerCase()) >= 0);
                if (win) {
                    root.claimed = root.claimed.concat([win]);
                    root.resumeOpened += 1;
                    root.progressDone += 1;
                    root.queue = root.queue.slice(1);
                    root.current = null;
                    root.stepPhase = "";
                    step.interval = 30;
                    step.restart();
                    return;
                }
                if (Date.now() >= root.deadline) {
                    root.resumeFailures = root.resumeFailures.concat([{ app: item.app, reason: "timeout" }]);
                    root.progressDone += 1;
                    root.queue = root.queue.slice(1);
                    root.current = null;
                    root.stepPhase = "";
                    step.interval = 30;
                    step.restart();
                    return;
                }
                step.interval = 200;
                step.restart();
            }
        }
    }

    function stop() {
        if (!busy) return;
        restoreGeneration += 1;
        step.stop();
        finishRestore(true);
    }

    function failureLines(failures) {
        const lines = [];
        const list = failures.slice(0, 4);
        for (let i = 0; i < list.length; i++) {
            const f = list[i];
            lines.push("• " + (f.app || "app") + " — " + reasonText(f.reason));
        }
        if (failures.length > list.length) lines.push(tf("notify_more", { n: failures.length - list.length }));
        return lines.join("\n");
    }

    function notifyBody(opened, failuresCount, skipped, failures) {
        const lines = [tf("notify_opened", { n: opened })];
        if (skipped > 0) lines.push(tf("notify_skipped", { n: skipped }));
        if (failuresCount > 0) {
            lines.push(tf("notify_failed", { n: failuresCount }));
            const extra = failureLines(failures);
            if (extra) lines.push(extra);
        }
        return lines.join("\n");
    }

    function finishRestore(canceled) {
        if (!busy) return;
        step.stop();
        const id = busy;
        const name = resumeSessionName || busyName;
        const failures = resumeFailures.slice();
        const skipped = resumeSkipped;
        const openedCount = resumeOpened;
        const started = resumeStartedAt || Date.now();
        if (claimed.length && id) {
            const map = Object.assign({}, opened);
            map[id] = (map[id] || []).concat(claimed);
            opened = map;
        }
        resetRestoreState();
        busy = "";
        busyName = "";

        if (reloadLists()) {
            const idx = sessions.findIndex(x => x.id === id);
            if (idx >= 0) {
                const list = copyList(sessions);
                const cur = Object.assign({}, list[idx]);
                cur.lastUsedAt = Date.now();
                list[idx] = cur;
                if (!save(list, [], null)) setFeedback("error", plugin.t("write_failed"));
            }
        } else {
            setFeedback("error", settingsError);
        }

        const feedbackName = name || plugin.t("title");
        if (canceled) {
            const text = tf("resume_canceled", { name: feedbackName, opened: openedCount });
            setFeedback("warn", text);
            plugin.notify(feedbackName, tf("resume_canceled_notify", {
                opened: openedCount, failed: failures.length, skipped: skipped
            }));
        } else if (!failures.length && !skipped) {
            const text = tf("resume_ok", { name: feedbackName, n: openedCount });
            setFeedback("ok", text);
            plugin.notify(feedbackName, tf("resume_ok_notify", { n: openedCount }));
        } else {
            const kind = (openedCount > 0 || skipped > 0) ? "warn" : "error";
            const text = tf("resume_partial", {
                name: feedbackName, opened: openedCount, failed: failures.length, skipped: skipped
            });
            setFeedback(kind, text);
            plugin.notify(feedbackName, notifyBody(openedCount, failures.length, skipped, failures));
        }

        appendHistory({
            kind: "resume",
            sessionId: id || "",
            name: feedbackName,
            ok: !canceled && failures.length === 0,
            opened: openedCount,
            failed: failures.length,
            skipped: skipped,
            canceled: canceled === true,
            durationMs: Math.max(0, Date.now() - started),
            details: failures
        });
    }

    function close(id) {
        if (busy === id) return;
        const now = allToplevels();
        const wins = (opened[id] || []).filter(t => now.indexOf(t) >= 0);
        wins.forEach(t => {
            try { t.close(); } catch (e) { plugin.log.warn("close window failed"); }
        });
        const map = Object.assign({}, opened);
        delete map[id];
        opened = map;
    }

    function quickResume(target) {
        let s = null;
        if (!target || target === "last") {
            s = quickResumeSession();
            if (!s) {
                plugin.notify(plugin.t("title"), plugin.t("history_empty_title"));
                return;
            }
        } else {
            s = sessions.find(x => x.id === target) || byName(target);
            if (!s) {
                plugin.notify(plugin.t("title"), tf("session_not_found_named", { name: target }));
                return;
            }
        }
        open(s.id);
    }

    function quote(a) { return "'" + String(a).replace(/'/g, "'\\''") + "'"; }

    // ------------------------------------------------------------ transfer

    function mergeImport(res, cb) {
        if (!reloadLists()) { cb({ ok: false, error: "settings_invalid" }); return; }
        const baseSessions = copyList(sessions);
        const usedIds = {};
        baseSessions.forEach(s => { usedIds[s.id] = true; });
        const usedNames = {};
        baseSessions.forEach(s => { usedNames[s.name.toLowerCase()] = true; });
        const profilesBefore = profiles.length;
        const newProfiles = copyList(profiles);
        const profileMap = {};
        asArray(res.profiles).forEach(p => {
            if (!p || !p.id || !p.name) return;
            let existing = newProfiles.find(x => x.id === p.id);
            if (!existing) existing = newProfiles.find(x => x.name.toLowerCase() === String(p.name).toLowerCase());
            if (existing) {
                profileMap[p.id] = existing.id;
                return;
            }
            if (newProfiles.length >= 50) return;
            const np = { id: cleanId(p.id) || ("p-" + String(Date.now()) + "-" + newProfiles.length), name: cleanLabel(p.name, 40) };
            if (!np.name || newProfiles.some(x => x.id === np.id || x.name.toLowerCase() === np.name.toLowerCase())) return;
            newProfiles.push(np);
            profileMap[p.id] = np.id;
        });

        let addedSessions = 0;
        let skippedOverflow = 0;
        asArray(res.sessions).forEach((raw, i) => {
            if (!raw || typeof raw !== "object") return;
            if (baseSessions.length >= maxSessions) { skippedOverflow += 1; return; }
            const items = [];
            asArray(raw.items).forEach(it => {
                if (!it || typeof it !== "object") return;
                const cmd = cleanCmd(it.cmd);
                if (!cmd) return;
                let ws = Math.round(Number(it.ws));
                if (!isFinite(ws)) ws = 1;
                items.push({
                    cmd: cmd,
                    ws: Math.max(1, Math.min(99, ws)),
                    key: cleanKey(it.key),
                    app: cleanApp(it.app) || appFromCmd(cmd)
                });
            });
            if (!items.length) return;
            let id = cleanId(raw.id);
            if (!id || usedIds[id]) {
                const base = String(Date.now()) + "-" + (i + 1);
                id = base;
                let n = 1;
                while (usedIds[id]) { n += 1; id = base + "-" + n; }
            }
            usedIds[id] = true;
            const sess = {
                id: id,
                name: uniqueName(cleanName(raw.name) || "Imported", "", usedNames),
                only: normOnly(raw.only),
                items: items
            };
            const mapped = profileMap[cleanId(raw.profile)] || "";
            if (mapped) sess.profile = mapped;
            if (isTs(raw.createdAt)) sess.createdAt = raw.createdAt;
            if (isTs(raw.updatedAt)) sess.updatedAt = raw.updatedAt;
            if (isTs(raw.lastUsedAt)) sess.lastUsedAt = raw.lastUsedAt;
            baseSessions.push(sess);
            addedSessions += 1;
        });

        save(baseSessions, [], (ok) => {
            if (!ok) { cb({ ok: false, error: "write_failed" }); return; }
            saveProfiles(newProfiles, (ok2) => {
                if (!ok2) { cb({ ok: false, error: "write_failed" }); return; }

                let historyChanged = false;
                const importedHistory = asArray(res.history);
                if (importedHistory.length) {
                    const known = {};
                    history.forEach(e => { known[e.id] = true; });
                    const merged = history.slice();
                    importedHistory.forEach(e => {
                        if (!e || !e.id || known[e.id]) return;
                        known[e.id] = true;
                        merged.push(e);
                        historyChanged = true;
                    });
                    if (historyChanged) {
                        merged.sort((a, b) => Number(b.ts || 0) - Number(a.ts || 0));
                        history = merged.slice(0, historyLimit);
                        persistHistory();
                    }
                }
                const report = Object.assign({}, res.report || {});
                report.sessions = addedSessions;
                report.profiles = newProfiles.length - profilesBefore;
                report.history = historyChanged ? res.history.length : 0;
                if (skippedOverflow > 0) {
                    report.skippedSessions = Number(report.skippedSessions || 0) + skippedOverflow;
                }
                cb({ ok: true, report: report });
            });
        });
    }

    function importData(path, cb) {
        if (importing || exporting) { cb({ ok: false, error: "busy" }); return; }
        const p = String(path || "").trim();
        if (!p) { cb({ ok: false, error: "bad_path" }); return; }
        importing = true;
        const job = plugin.run(["python3", helperPath, "import", p], {
            timeout: 20000,
            onExit: (code, out) => {
                importing = false;
                let res = null;
                try { res = JSON.parse(out); } catch (e) { res = null; }
                if (code !== 0 || !res) {
                    plugin.log.warn("import failed (" + code + ")");
                    cb({ ok: false, error: "helper_failed" });
                    return;
                }
                if (!res.ok) { cb(res); return; }
                mergeImport(res, cb);
            }
        });
        if (!job) {
            importing = false;
            cb({ ok: false, error: "no_perm" });
        }
    }

    function exportData(path, overwrite, cb) {
        if (importing || exporting) { cb({ ok: false, error: "busy" }); return; }
        const p = String(path || "").trim();
        if (!p) { cb({ ok: false, error: "bad_path" }); return; }
        exporting = true;
        const payload = JSON.stringify({
            sessions: sessions,
            profiles: profiles,
            history: history,
            overwrite: overwrite === true
        });
        const job = plugin.run(["python3", helperPath, "export", p], {
            input: payload,
            timeout: 20000,
            onExit: (code, out) => {
                exporting = false;
                let res = null;
                try { res = JSON.parse(out); } catch (e) { res = null; }
                if (code !== 0 || !res) {
                    plugin.log.warn("export failed (" + code + ")");
                    cb({ ok: false, error: "helper_failed" });
                    return;
                }
                if (!res.ok) plugin.log.warn("export rejected: " + String(res.error || "unknown"));
                cb(res);
            }
        });
        if (!job) {
            exporting = false;
            cb({ ok: false, error: "no_perm" });
        }
    }

    Ipc {
        function open(name: string) { const s = root.byName(name); if (s) root.open(s.id); }
        function close(name: string) { const s = root.byName(name); if (s) root.close(s.id); }
        function list(): string { return root.sessions.map(s => s.name).join("\n"); }
        function quickResume(target: string) { root.quickResume(target); }
    }
}
