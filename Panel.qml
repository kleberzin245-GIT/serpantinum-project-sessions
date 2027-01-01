import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import qs.sdk

Popup {
    id: root

    readonly property var main: plugin ? plugin.main : null

    property string tab: "sessions"      // sessions | history | transfer (main tabs)
    property string view: "list"         // list | detail | edit | profiles
    property string search: ""
    property string profileFilter: ""
    property var draft: null
    property string editError: ""
    property int editErrorIndex: -1
    property bool editSaving: false
    property string armed: ""
    property string detailId: ""
    property string exportPath: "~/project-sessions-backup.json"
    property string importPath: ""
    property string transferMsg: ""
    property string transferKind: ""
    property bool exportArmed: false
    property string profileInput: ""
    property string renameProfileId: ""
    property string profileError: ""
    property int nowTick: 0
    property string feedbackText: ""
    property string feedbackKind: ""
    property bool feedbackVisible: false
    property int editRev: 0

    readonly property var quickSession: main ? main.quickResumeSession() : null
    readonly property var detailSession: main && detailId !== "" ? main.sessions.find(s => s.id === detailId) : null
    readonly property var profileOptions: profileChoices().map(function(p) { return p.name; })
    readonly property var profileIds: profileChoices().map(function(p) { return p.id; })
    readonly property int draftProfileIndex: {
        if (!root.draft) return 0;
        const idx = root.profileIds.indexOf(root.draft.profile || "");
        return idx >= 0 ? idx : 0;
    }

    readonly property var filteredSessions: {
        if (!main) return [];
        const q = search.trim().toLowerCase();
        return main.sessions.filter(s => {
            if (profileFilter === "__none__" && s.profile) return false;
            if (profileFilter !== "" && profileFilter !== "__none__" && s.profile !== profileFilter) return false;
            if (!q) return true;
            if (String(s.name || "").toLowerCase().indexOf(q) >= 0) return true;
            return root.asArray(s.items).some(i =>
                i && (String(i.app || "").toLowerCase().indexOf(q) >= 0 ||
                String(i.cmd || "").toLowerCase().indexOf(q) >= 0));
        });
    }

    // ------------------------------------------------------------ helpers

    function t(k, f) { return plugin.t(k, f); }
    function tf(k, args) {
        let s = plugin.t(k, k);
        if (args) for (let key in args) s = s.split("{" + key + "}").join(String(args[key]));
        return s;
    }
    function cloneDraft() {
        if (!root.draft) return;
        root.draft = JSON.parse(JSON.stringify(root.draft));
    }
    function asArray(v) {
        if (!v) return [];
        if (typeof v === "string" || typeof v === "number" || typeof v === "boolean") return [];
        if (Array.isArray(v)) return v;
        const out = [];
        const n = Number(v.length);
        if (isFinite(n) && n > 0) {
            for (let i = 0; i < n; i++) out.push(v[i]);
        }
        return out;
    }
    function reasonText(reason) {
        return root.t("reason_" + reason, root.t("reason_unknown", "failed"));
    }
    function issueText(reason) {
        return root.t("issue_" + reason, root.t("issue_invalid", "Invalid command"));
    }
    function timeAgo(ts) {
        void root.nowTick;
        const n = Number(ts);
        if (!isFinite(n) || n <= 0) return "";
        const diff = Math.max(0, Date.now() - n);
        if (diff < 60000) return root.t("time_now");
        if (diff < 3600000) return root.tf("time_min", { n: Math.floor(diff / 60000) });
        if (diff < 86400000) return root.tf("time_hour", { n: Math.floor(diff / 3600000) });
        if (diff < 7 * 86400000) return root.tf("time_day", { n: Math.floor(diff / 86400000) });
        return Qt.formatDate(new Date(n), "yyyy-MM-dd");
    }
    function dateText(ts) {
        const n = Number(ts);
        if (!isFinite(n) || n <= 0) return "";
        return Qt.formatDateTime(new Date(n), "yyyy-MM-dd HH:mm");
    }
    function countApps(s) {
        const n = root.asArray(s ? s.items : null).length;
        return n === 1 ? root.t("count_app_one") : root.tf("count_apps", { n: n });
    }
    function sessionMeta(s) {
        return root.countApps(s) + (s && s.only ? " · " + root.tf("workspace_badge", { n: s.only }) : "");
    }
    function quickMeta(s) {
        if (!s) return "";
        const when = root.timeAgo(s.lastUsedAt || s.updatedAt || s.createdAt);
        return root.countApps(s) + (when ? " · " + root.tf("last_used", { time: when }) : "");
    }
    function headerTitle() {
        if (root.view === "edit") return root.t("edit_title");
        if (root.view === "detail") return root.t("detail_title");
        if (root.view === "profiles") return root.t("profile_manage_title");
        return root.t("title");
    }
    function headerSubtitle() {
        if (root.view === "edit") return "";
        if (root.view === "detail") return root.detailSession ? root.detailSession.name : "";
        if (root.view === "profiles") return root.tf("header_profiles", { n: root.main ? root.main.profiles.length : 0 });
        if (root.tab === "history") return root.tf("header_history", { n: root.main ? root.main.history.length : 0 });
        if (root.tab === "transfer") return root.t("transfer_title");
        const n = root.main ? root.main.sessions.length : 0;
        return root.tf("header_sessions", { n: n }) + " · " + (root.main && root.main.autoSaveOn ? root.t("auto_save_status_on") : root.t("auto_save_status_off"));
    }
    function captureProfile() {
        if (root.profileFilter === "" || root.profileFilter === "__none__") return "";
        return root.main && root.main.profiles.some(p => p.id === root.profileFilter) ? root.profileFilter : "";
    }
    function profileChoices() {
        const out = [{ id: "", name: root.t("profile_none") }];
        if (root.main) root.main.profiles.forEach(p => out.push({ id: p.id, name: p.name }));
        return out;
    }
    function profileFilterChoices() {
        const out = [{ id: "", name: root.t("profile_all") }];
        if (root.main) {
            root.main.profiles.forEach(p => out.push({ id: p.id, name: p.name }));
            if (root.main.sessions.some(s => !s.profile)) out.push({ id: "__none__", name: root.t("profile_unassigned") });
        }
        return out;
    }
    function feedbackColor(kind) {
        if (kind === "ok") return plugin.theme.green;
        if (kind === "warn") return plugin.theme.peach;
        if (kind === "error") return plugin.theme.red;
        if (kind === "info") return plugin.theme.blue;
        return plugin.theme.subtext0;
    }
    function transferColor(kind) {
        if (kind === "ok") return plugin.theme.green;
        if (kind === "warn") return plugin.theme.peach;
        if (kind === "error") return plugin.theme.red;
        return plugin.theme.subtext0;
    }

    // ------------------------------------------------------------ actions

    function syncFeedback() {
        if (!root.main) return;
        const fb = root.main.lastFeedback;
        if (!fb || !fb.text) return;
        root.feedbackText = fb.text;
        root.feedbackKind = fb.kind || "info";
        root.feedbackVisible = true;
        feedbackTimer.restart();
    }
    function confirm(key) {
        if (root.armed === key) {
            root.armed = "";
            return true;
        }
        root.armed = key;
        disarm.restart();
        return false;
    }
    function switchTab(id) {
        root.tab = id;
        root.view = "list";
        root.armed = "";
        root.editError = "";
        root.exportArmed = false;
        root.transferMsg = "";
        root.transferKind = "";
    }
    function openDetail(id) {
        root.detailId = id;
        root.view = "detail";
        root.tab = "sessions";
        root.armed = "";
        root.editError = "";
        if (root.main) root.main.inspect(id);
    }
    function startEdit(s) {
        if (!s) return;
        const copy = JSON.parse(JSON.stringify(s));
        copy.items = root.asArray(copy.items).map(i => ({ cmd: String(i.cmd || ""), ws: Number(i.ws) || 1, key: String(i.key || ""), app: String(i.app || "") }));
        const pid = String(copy.profile || "");
        copy.profile = root.main && root.main.profiles.some(p => p.id === pid) ? pid : "";
        root.draft = copy;
        editNameInput.text = String(copy.name || "");
        root.editRev += 1;
        root.view = "edit";
        root.tab = "sessions";
        root.armed = "";
        root.editError = "";
        root.editErrorIndex = -1;
        root.editSaving = false;
        profileDrop.currentIndex = Math.max(0, root.profileIds.indexOf(copy.profile || ""));
    }
    function cancelEdit() {
        root.draft = null;
        editNameInput.text = "";
        root.view = "list";
        root.armed = "";
        root.editError = "";
        root.editErrorIndex = -1;
        root.editSaving = false;
    }
    function addDraftItem() {
        if (!root.draft) return;
        const d = JSON.parse(JSON.stringify(root.draft));
        d.items.push({ cmd: "", ws: 1, key: "", app: "" });
        root.draft = d;
        root.editError = "";
        root.editErrorIndex = -1;
    }
    function removeDraftItem(index) {
        if (!root.draft) return;
        const d = JSON.parse(JSON.stringify(root.draft));
        d.items.splice(index, 1);
        root.draft = d;
        if (root.editErrorIndex === index) {
            root.editError = "";
            root.editErrorIndex = -1;
        } else if (root.editErrorIndex > index) {
            root.editErrorIndex -= 1;
        }
    }
    function setDraftProfile(id) {
        if (!root.draft || (root.draft.profile || "") === id) return;
        const d = JSON.parse(JSON.stringify(root.draft));
        d.profile = id;
        root.draft = d;
    }
    function updateDraftField(field, value) {
        if (!root.draft || root.draft[field] === value) return;
        root.draft[field] = value;
        root.editRev += 1;
        if (field === "name" || field === "profile") root.editError = "";
    }
    function updateDraftItem(index, field, value) {
        const it = root.draft && root.draft.items ? root.draft.items[index] : null;
        if (!it || it[field] === value) return;
        it[field] = value;
        root.editRev += 1;
        if (root.editErrorIndex === index) {
            root.editError = "";
            root.editErrorIndex = -1;
        }
    }
    function draftItemIssue(index) {
        return root.editErrorIndex === index && root.editError !== "";
    }
    function saveEdit() {
        if (!root.main || !root.draft || root.editSaving) return;
        root.editSaving = true;
        root.editError = "";
        root.editErrorIndex = -1;
        root.main.saveDraft(root.draft, function(res) {
            root.editSaving = false;
            if (res.ok) {
                root.draft = null;
                root.view = "list";
                root.armed = "";
                return;
            }
            if (res.code === "unsafe_command") {
                root.editErrorIndex = Number(res.index);
                const n = Number(res.index) >= 0 ? Number(res.index) + 1 : "?";
                root.editError = root.tf("edit_error_index", { n: n, reason: root.issueText(res.reason) });
            } else if (["name_empty", "name_taken", "no_items", "busy", "too_many_items"].indexOf(res.code) >= 0) {
                root.editError = root.t("edit_err_" + res.code);
            } else if (res.code === "validation_failed") {
                root.editError = root.t("edit_err_validation_failed");
            } else if (res.code === "no_perm") {
                root.editError = root.t("need_permissions");
            } else if (res.code === "settings_invalid") {
                root.editError = root.t("edit_err_settings_invalid");
            } else if (res.code === "write_failed") {
                root.editError = root.t("edit_err_write_failed");
            } else if (res.code === "session_changed") {
                root.editError = root.t("edit_err_session_changed");
            } else {
                root.editError = root.t("edit_err_generic");
            }
        });
    }
    function duplicateSession(id) {
        if (!root.main) return;
        const nid = root.main.duplicate(id);
        if (nid && root.view === "detail") {
            root.detailId = nid;
            root.main.inspect(nid);
        }
        root.armed = "";
    }
    function deleteSession(id) {
        if (!root.main) return;
        root.main.remove(id);
        root.armed = "";
        if (root.detailId === id) root.detailId = "";
        if (root.view === "detail" || root.view === "edit") {
            root.view = "list";
            root.draft = null;
        }
    }
    function resumeFromPanel(s) {
        if (!root.main || !s || root.main.busy || root.main.capturing) return;
        if (root.main.open(s.id) && plugin.setting("closeOnResume", true) !== false) root.close();
    }
    function setProfileInput(value) {
        const v = String(value || "");
        root.profileInput = v;
        profileInputField.text = v;
    }
    function openProfiles() {
        root.view = "profiles";
        root.tab = "sessions";
        root.armed = "";
        root.profileError = "";
        root.renameProfileId = "";
        root.setProfileInput("");
    }
    function profileErrorText(code) {
        if (code === "empty") return root.t("profile_err_empty");
        if (code === "taken") return root.t("profile_err_taken");
        if (code === "limit") return root.t("profile_err_limit");
        return root.t("profile_err_generic");
    }
    function profileAddOrRename() {
        if (!root.main) return;
        const res = root.renameProfileId !== ""
            ? root.main.renameProfile(root.renameProfileId, root.profileInput)
            : root.main.addProfile(root.profileInput);
        if (!res || !res.ok) {
            root.profileError = root.profileErrorText(res ? res.code : "");
            return;
        }
        if (root.renameProfileId !== "") root.main.setFeedback("ok", root.t("profile_updated"));
        else root.main.setFeedback("ok", root.t("profile_created"));
        root.setProfileInput("");
        root.renameProfileId = "";
        root.profileError = "";
    }
    function startRenameProfile(p) {
        root.renameProfileId = p.id;
        root.setProfileInput(p.name);
        root.profileError = "";
    }
    function cancelRenameProfile() {
        root.renameProfileId = "";
        root.setProfileInput("");
        root.profileError = "";
    }
    function deleteProfile(id) {
        if (!root.main) return;
        if (root.profileFilter === id) root.profileFilter = "";
        if (root.renameProfileId === id) root.cancelRenameProfile();
        root.main.removeProfile(id);
        root.armed = "";
    }

    function transferError(code) {
        return root.t("transfer_err_" + String(code || "generic"), root.t("transfer_err_generic"));
    }
    function runExport(overwrite) {
        if (!root.main) return;
        root.transferMsg = "";
        root.transferKind = "";
        root.exportArmed = false;
        root.armed = "";
        root.main.exportData(root.exportPath, overwrite === true, function(res) {
            if (res && res.ok) {
                root.transferKind = "ok";
                root.transferMsg = root.tf("export_ok", { n: res.sessions, path: res.path });
            } else if (res && res.error === "exists") {
                root.exportArmed = true;
                root.armed = "export";
                disarm.restart();
                root.transferKind = "warn";
                root.transferMsg = root.t("export_err_exists");
            } else {
                root.transferKind = "error";
                root.transferMsg = root.transferError(res ? res.error : "generic");
            }
        });
    }
    function runImport() {
        if (!root.main) return;
        root.transferMsg = "";
        root.transferKind = "";
        root.exportArmed = false;
        root.armed = "";
        root.main.importData(root.importPath, function(res) {
            if (!res || !res.ok) {
                root.transferKind = "error";
                root.transferMsg = root.transferError(res ? res.error : "generic");
                return;
            }
            const rep = res.report || {};
            let msg = root.tf("import_ok", { sessions: Number(rep.sessions || 0), profiles: Number(rep.profiles || 0) });
            if (Number(rep.skippedItems || 0) > 0 || Number(rep.skippedSessions || 0) > 0) {
                msg += "\n" + root.tf("import_skipped", {
                    items: Number(rep.skippedItems || 0),
                    sessions: Number(rep.skippedSessions || 0)
                });
            }
            const issues = root.asArray(rep.issues);
            if (issues.length > 0) {
                msg += "\n" + root.t("import_issues");
                issues.slice(0, 3).forEach(function(it) {
                    msg += "\n• " + (it.session || "?") + (it.app ? " / " + it.app : "") + " — " + root.issueText(it.error);
                });
                if (issues.length > 3) msg += "\n" + root.tf("notify_more", { n: issues.length - 3 });
            }
            root.transferKind = (issues.length > 0 || rep.skippedItems > 0 || rep.skippedSessions > 0) ? "warn" : "ok";
            root.transferMsg = msg;
        });
    }

    // ------------------------------------------------------------ history & detail helpers

    function historyTitle(e) {
        return root.tf("history_entry_" + String(e.kind || "resume"), { name: e.name || root.t("title") });
    }
    function historyMeta(e) {
        const parts = [];
        if (e.ts) parts.push(root.timeAgo(e.ts));
        if (e.kind === "capture" || e.kind === "update") {
            parts.push(root.tf("hist_saved", { n: Number(e.opened || 0) }));
        } else {
            parts.push(root.tf("hist_opened", { n: Number(e.opened || 0) }));
            if (Number(e.skipped || 0) > 0) parts.push(root.tf("hist_skipped", { n: Number(e.skipped) }));
        }
        if (Number(e.failed || 0) > 0) parts.push(root.tf("hist_failed", { n: Number(e.failed) }));
        if (e.canceled === true) parts.push(root.t("hist_canceled"));
        return parts.join(" · ");
    }
    function historyDetails(e) {
        const list = root.asArray(e.details);
        if (!list.length) return "";
        const parts = list.slice(0, 3).map(function(d) {
            return "• " + (d.app || "app") + " — " + root.reasonText(d.reason);
        });
        if (list.length > 3) parts.push(root.tf("notify_more", { n: list.length - 3 }));
        return parts.join("\n");
    }
    function historyEntryFor(id) {
        if (!root.main) return null;
        return root.main.sessions.find(s => s.id === id) || null;
    }
    function detailRows(s) {
        if (!s) return [];
        const sorted = root.asArray(s.items).map(function(it, i) { return { it: it, i: i }; })
            .sort(function(a, b) { return (Number(a.it.ws) || 1) - (Number(b.it.ws) || 1) || a.i - b.i; });
        const rows = [];
        let lastWs = -1;
        sorted.forEach(function(entry) {
            const ws = Number(entry.it.ws) || 1;
            if (ws !== lastWs) {
                rows.push({ type: "header", ws: ws, key: "h-" + ws });
                lastWs = ws;
            }
            rows.push({ type: "item", item: entry.it, index: entry.i, key: "i-" + entry.i });
        });
        return rows;
    }
    function workspaceCount(s) {
        const seen = {};
        root.asArray(s ? s.items : null).forEach(function(it) { seen[Number(it && it.ws) || 1] = true; });
        return Object.keys(seen).length;
    }
    function detailMeta(s) {
        if (!s) return "";
        const parts = [root.countApps(s), root.tf("count_workspaces", { n: root.workspaceCount(s) })];
        const last = s.lastUsedAt || s.updatedAt || s.createdAt;
        if (last) parts.push(root.tf("last_used", { time: root.timeAgo(last) }));
        return parts.join(" · ");
    }
    function inspectionFor(id) {
        if (!root.main) return null;
        const all = root.main.inspections || {};
        return all[id] || null;
    }
    function detailIssue(id, index) {
        const insp = root.inspectionFor(id);
        if (!insp || !insp.results) return null;
        const r = root.asArray(insp.results)[index];
        return r && !r.ok ? r : null;
    }
    function detailIssueCount(id) {
        const insp = root.inspectionFor(id);
        if (!insp || !insp.results) return -1;
        return root.asArray(insp.results).filter(function(r) { return !r.ok; }).length;
    }
    function inspectionSummary(id) {
        const insp = root.inspectionFor(id);
        if (!insp) return { state: "", text: "" };
        if (insp.pending) return { state: "info", text: root.t("inspect_pending") };
        if (!insp.results || insp.error !== "") {
            return { state: "warn", text: root.t("inspect_failed") };
        }
        const bad = root.asArray(insp.results).filter(function(r) { return !r.ok; });
        if (!bad.length) return { state: "ok", text: root.t("inspect_ok") };
        const missing = bad.filter(function(r) { return r.error === "unavailable"; }).length;
        const blocked = bad.length - missing;
        const parts = [];
        if (missing > 0) parts.push(root.tf("inspect_missing", { n: missing }));
        if (blocked > 0) parts.push(root.tf("inspect_blocked", { n: blocked }));
        return {
            state: blocked > 0 ? "error" : "warn",
            text: root.t("inspect_problems") + " " + parts.join(" · ")
        };
    }
    function stateColor(state) {
        if (state === "ok") return plugin.theme.green;
        if (state === "warn") return plugin.theme.peach;
        if (state === "error") return plugin.theme.red;
        return plugin.theme.blue;
    }
    function workspaceLabel(n) {
        return root.tf("workspace_header", { n: n });
    }
    function wsCount(s, ws) {
        return root.asArray(s ? s.items : null).filter(function(i) {
            return (Number(i && i.ws) || 1) === (Number(ws) || 1);
        }).length;
    }

    // ------------------------------------------------------------ lifecycle

    onShownChanged: {
        if (!shown) {
            root.view = "list";
            root.draft = null;
            root.armed = "";
            root.editError = "";
            root.editErrorIndex = -1;
            root.editSaving = false;
            root.exportArmed = false;
            root.profileError = "";
            root.renameProfileId = "";
            root.feedbackVisible = false;
        } else {
            root.syncFeedback();
        }
    }

    Connections {
        target: root.main
        ignoreUnknownSignals: true
        function onLastFeedbackChanged() { root.syncFeedback(); }
        function onSessionsChanged() {
            if (root.view === "detail" && root.detailId && root.main) root.main.inspect(root.detailId);
        }
    }

    Timer { id: disarm; interval: 3000; onTriggered: { root.armed = ""; root.exportArmed = false; } }
    Timer {
        id: feedbackTimer
        interval: 7000
        onTriggered: if (root.feedbackKind !== "error") root.feedbackVisible = false
    }
    Timer {
        interval: 60000
        repeat: true
        running: root.shown
        onTriggered: root.nowTick += 1
    }

    Rectangle {
        id: card
        anchors.fill: parent
        color: Qt.alpha(plugin.theme.base, plugin.theme.elementOpacity)
        radius: plugin.theme.borderRadius

        Loader {
            id: blurLoader
            z: -1
            anchors.fill: parent
            active: root.shown
            source: "Blur.qml"
            onItemChanged: {
                if (item) {
                    item.radius = card.radius
                    item.surfaceEnabled = root.shown
                }
            }
        }

        readonly property Item glassBackdropItem: blurLoader.item

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: plugin.s(14)
            spacing: plugin.s(8)

            // ------------------------------------------------ header
            RowLayout {
                Layout.fillWidth: true
                spacing: plugin.s(8)
                Rectangle {
                    Layout.preferredWidth: plugin.s(30)
                    Layout.preferredHeight: plugin.s(30)
                    radius: plugin.theme.borderRadius
                    color: Qt.alpha(plugin.theme.blue, 0.16)
                    PluginIcon {
                        anchors.centerIn: parent
                        text: root.view === "profiles" ? "󰒓" : root.view === "edit" ? "󰏫" : root.view === "detail" ? "󰋼" : "󰉋"
                        font.pixelSize: plugin.s(15)
                        color: plugin.theme.blue
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    PluginText {
                        Layout.fillWidth: true
                        text: root.headerTitle()
                        font.bold: true
                        font.pixelSize: plugin.s(14)
                        elide: Text.ElideRight
                    }
                    PluginText {
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: root.headerSubtitle()
                        font.pixelSize: plugin.s(9)
                        color: plugin.theme.subtext0
                        elide: Text.ElideRight
                    }
                }
                PluginButton {
                    text: "×"
                    Layout.preferredWidth: plugin.s(30)
                    Layout.preferredHeight: plugin.s(30)
                    horizontalPadding: plugin.s(4)
                    textFontSize: plugin.s(18)
                    accentColor: plugin.theme.surface1
                    textColor: plugin.theme.text
                    onClicked: root.close()
                }
            }

            Rectangle {
                visible: root.view === "list"
                Layout.fillWidth: true
                Layout.preferredHeight: plugin.s(32)
                radius: plugin.theme.borderRadius
                color: plugin.theme.surface0

                RowLayout {
                    anchors.fill: parent
                    anchors.margins: plugin.s(3)
                    spacing: plugin.s(2)
                    Repeater {
                        model: [
                            { id: "sessions", key: "tab_sessions", icon: "󰉋" },
                            { id: "history", key: "tab_history", icon: "󰥔" },
                            { id: "transfer", key: "tab_transfer", icon: "󰑕" }
                        ]
                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: plugin.theme.borderRadius
                            color: root.tab === modelData.id ? plugin.theme.surface2 : (tabHover.hovered ? Qt.alpha(plugin.theme.surface2, 0.45) : "transparent")
                            Behavior on color { ColorAnimation { duration: 120 } }
                            HoverHandler { id: tabHover; enabled: root.tab !== modelData.id }
                            RowLayout {
                                anchors.centerIn: parent
                                spacing: plugin.s(5)
                                PluginIcon {
                                    text: modelData.icon
                                    font.pixelSize: plugin.s(12)
                                    color: root.tab === modelData.id ? plugin.theme.text : plugin.theme.subtext0
                                }
                                PluginText {
                                    text: root.t(modelData.key)
                                    font.pixelSize: plugin.s(11)
                                    color: root.tab === modelData.id ? plugin.theme.text : plugin.theme.subtext0
                                }
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.switchTab(modelData.id)
                            }
                        }
                    }
                }
            }

            // ------------------------------------------------ restoring progress
            Rectangle {
                visible: root.main !== null && root.main.busy !== ""
                Layout.fillWidth: true
                Layout.preferredHeight: plugin.s(36)
                radius: plugin.theme.borderRadius
                color: Qt.alpha(plugin.theme.blue, 0.16)
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: plugin.s(10)
                    anchors.rightMargin: plugin.s(5)
                    spacing: plugin.s(8)
                    PluginIcon {
                        text: "󰑮"
                        font.pixelSize: plugin.s(14)
                        color: plugin.theme.blue
                    }
                    PluginText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        font.pixelSize: plugin.s(10)
                        text: root.main && root.main.progressTotal > 0
                            ? root.tf("opening_progress", { name: root.main.busyName || "", done: root.main.progressDone, total: root.main.progressTotal })
                            : root.tf("opening_scan", { name: root.main ? (root.main.busyName || "") : "" })
                    }
                    PluginButton {
                        text: root.t("stop_restore")
                        onClicked: if (root.main) root.main.stop()
                    }
                }
            }

            // ------------------------------------------------ feedback
            Rectangle {
                visible: root.feedbackVisible && root.feedbackText !== ""
                Layout.fillWidth: true
                implicitHeight: fbText.implicitHeight + plugin.s(12)
                radius: plugin.theme.borderRadius
                color: Qt.alpha(root.feedbackColor(root.feedbackKind), 0.16)
                PluginText {
                    id: fbText
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: plugin.s(9)
                    anchors.rightMargin: plugin.s(9)
                    wrapMode: Text.WordWrap
                    font.pixelSize: plugin.s(10)
                    color: root.feedbackColor(root.feedbackKind)
                    text: root.feedbackText
                }
            }

            // ------------------------------------------------ sessions list
            ColumnLayout {
                visible: root.view === "list" && root.tab === "sessions"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: plugin.s(7)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(6)
                    PluginInput {
                        id: searchInput
                        Layout.fillWidth: true
                        placeholderText: root.t("search_placeholder")
                        maximumLength: 80
                        Component.onCompleted: text = root.search
                        onTextEdited: root.search = text
                    }
                    PluginButton {
                        text: root.t("profiles")
                        onClicked: root.openProfiles()
                    }
                }

                Flickable {
                    visible: root.main !== null && (root.main.profiles.length > 0 || root.profileFilter !== "")
                    Layout.fillWidth: true
                    Layout.preferredHeight: plugin.s(24)
                    clip: true
                    contentWidth: filterChips.width
                    contentHeight: height
                    boundsBehavior: Flickable.StopAtBounds

                    Row {
                        id: filterChips
                        height: parent.height
                        spacing: plugin.s(5)
                        Repeater {
                            model: root.profileFilterChoices()
                            Rectangle {
                                required property var modelData
                                readonly property bool active: root.profileFilter === modelData.id
                                width: filterChipText.implicitWidth + plugin.s(16)
                                height: plugin.s(22)
                                radius: plugin.s(11)
                                color: active ? Qt.alpha(plugin.theme.blue, 0.30) : (chipHover.hovered ? plugin.theme.surface1 : plugin.theme.surface0)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                HoverHandler { id: chipHover }
                                PluginText {
                                    id: filterChipText
                                    anchors.centerIn: parent
                                    text: modelData.name
                                    font.pixelSize: plugin.s(9)
                                    color: active ? plugin.theme.text : plugin.theme.subtext0
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: { root.profileFilter = modelData.id; root.armed = ""; }
                                }
                            }
                        }
                    }
                }

                Flickable {
                    id: sessionsFlick
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: sessionsCol.height
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                        width: plugin.s(4)
                        contentItem: Rectangle { color: plugin.theme.surface2; radius: plugin.s(2); implicitWidth: plugin.s(4) }
                        background: Item {}
                    }

                    Column {
                        id: sessionsCol
                        width: sessionsFlick.width - plugin.s(10)
                        spacing: plugin.s(6)

                        // quick resume
                        Rectangle {
                            visible: root.quickSession !== null && root.search.trim() === "" && root.profileFilter === ""
                            width: sessionsCol.width
                            height: plugin.s(60)
                            radius: plugin.theme.borderRadius
                            color: Qt.alpha(plugin.theme.blue, 0.14)
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: plugin.s(10)
                                anchors.rightMargin: plugin.s(8)
                                spacing: plugin.s(8)
                                Image {
                                    visible: plugin.setting("showIcons", true) !== false
                                    source: root.main && root.quickSession ? root.main.icon(root.quickSession) : ""
                                    sourceSize: Qt.size(plugin.s(28), plugin.s(28))
                                    Layout.preferredWidth: plugin.s(28)
                                    Layout.preferredHeight: plugin.s(28)
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    PluginText {
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                        text: root.t("quick_resume_title")
                                        font.pixelSize: plugin.s(9)
                                        color: plugin.theme.blue
                                    }
                                    PluginText {
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                        text: root.quickSession ? root.quickSession.name : ""
                                        font.bold: true
                                        font.pixelSize: plugin.s(12)
                                    }
                                    PluginText {
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                        text: root.quickSession ? root.quickMeta(root.quickSession) : ""
                                        font.pixelSize: plugin.s(9)
                                        color: plugin.theme.subtext0
                                    }
                                }
                                PluginButton {
                                    readonly property bool busyThis: root.main !== null && root.quickSession !== null && root.main.busy === root.quickSession.id
                                    text: busyThis ? root.t("opening") : root.t("resume")
                                    enabled: root.main !== null && root.main.busy === "" && !root.main.capturing
                                    opacity: enabled ? 1 : 0.55
                                    accentColor: plugin.theme.blue
                                    textColor: plugin.theme.crust
                                    onClicked: root.resumeFromPanel(root.quickSession)
                                }
                            }
                        }

                        // empty / no results
                        ColumnLayout {
                            visible: root.filteredSessions.length === 0
                            width: sessionsCol.width
                            spacing: plugin.s(6)
                            Item { Layout.fillWidth: true; Layout.preferredHeight: plugin.s(10) }
                            Item {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: plugin.s(54)
                                Layout.preferredHeight: plugin.s(54)
                                Rectangle {
                                    anchors.fill: parent
                                    radius: width / 2
                                    color: Qt.alpha(plugin.theme.surface1, 0.55)
                                }
                                PluginIcon {
                                    anchors.centerIn: parent
                                    text: root.main && root.main.sessions.length === 0 ? "󰉋" : "󰍉"
                                    font.pixelSize: plugin.s(24)
                                    color: plugin.theme.subtext0
                                }
                            }
                            PluginText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                text: root.main && root.main.sessions.length === 0 ? root.t("empty_title") : root.t("no_results_title")
                                font.bold: true
                                font.pixelSize: plugin.s(13)
                            }
                            PluginText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                text: root.main && root.main.sessions.length === 0 ? root.t("empty") : root.t("no_results")
                                font.pixelSize: plugin.s(10)
                                color: plugin.theme.subtext0
                            }
                            PluginButton {
                                visible: root.main !== null && root.main.sessions.length > 0
                                Layout.alignment: Qt.AlignHCenter
                                text: root.t("clear_search")
                                onClicked: { root.search = ""; searchInput.text = ""; root.profileFilter = ""; }
                            }
                        }

                        // session cards
                        Repeater {
                            model: root.filteredSessions
                            Rectangle {
                                id: sessionCard
                                required property var modelData
                                readonly property bool running: root.main !== null && root.main.isOpen(modelData.id)
                                readonly property bool busyThis: root.main !== null && root.main.busy === modelData.id
                                readonly property string profileLabel: root.main && modelData.profile ? root.main.profileName(modelData.profile) : ""
                                width: sessionsCol.width
                                height: plugin.s(58)
                                radius: plugin.theme.borderRadius
                                color: Qt.alpha(cardHover.hovered ? plugin.theme.surface1 : plugin.theme.surface0, plugin.theme.elementOpacity)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                HoverHandler { id: cardHover }
                                opacity: root.main && root.main.busy !== "" && !busyThis ? 0.6 : 1.0

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: plugin.s(10)
                                    anchors.rightMargin: plugin.s(7)
                                    spacing: plugin.s(6)
                                    Image {
                                        visible: plugin.setting("showIcons", true) !== false
                                        source: root.main ? root.main.icon(modelData) : ""
                                        sourceSize: Qt.size(plugin.s(26), plugin.s(26))
                                        Layout.preferredWidth: plugin.s(26)
                                        Layout.preferredHeight: plugin.s(26)
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: plugin.s(2)
                                        PluginText {
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                            text: modelData.name
                                            font.bold: true
                                            font.pixelSize: plugin.s(12)
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: plugin.s(4)
                                            PluginText {
                                                Layout.fillWidth: true
                                                elide: Text.ElideRight
                                                text: root.sessionMeta(modelData)
                                                font.pixelSize: plugin.s(9)
                                                color: plugin.theme.subtext0
                                            }
                                            Rectangle {
                                                visible: modelData.auto === true
                                                implicitWidth: autoBadge.implicitWidth + plugin.s(10)
                                                implicitHeight: plugin.s(15)
                                                radius: plugin.s(4)
                                                color: Qt.alpha(plugin.theme.peach, 0.18)
                                                PluginText {
                                                    id: autoBadge
                                                    anchors.centerIn: parent
                                                    text: root.t("badge_auto")
                                                    font.pixelSize: plugin.s(9)
                                                    color: plugin.theme.peach
                                                }
                                            }
                                            Rectangle {
                                                visible: profileLabel !== ""
                                                implicitWidth: profBadge.implicitWidth + plugin.s(10)
                                                implicitHeight: plugin.s(15)
                                                radius: plugin.s(4)
                                                color: Qt.alpha(plugin.theme.mauve, 0.18)
                                                PluginText {
                                                    id: profBadge
                                                    anchors.centerIn: parent
                                                    text: profileLabel
                                                    font.pixelSize: plugin.s(9)
                                                    color: plugin.theme.mauve
                                                }
                                            }
                                        }
                                    }
                                    PluginIconButton {
                                        icon: "󰋼"
                                        accentColor: plugin.theme.surface1
                                        Layout.preferredWidth: plugin.s(28)
                                        Layout.preferredHeight: plugin.s(28)
                                        onClicked: root.openDetail(modelData.id)
                                    }
                                    PluginButton {
                                        text: root.t("edit")
                                        enabled: root.main !== null && root.main.busy === "" && !root.main.capturing
                                        opacity: enabled ? 1 : 0.5
                                        onClicked: root.startEdit(modelData)
                                    }
                                    PluginButton {
                                        text: root.t(root.armed === "u" + modelData.id ? "confirm" : "update")
                                        enabled: root.main !== null && root.main.busy === "" && !root.main.capturing
                                        opacity: enabled ? 1 : 0.5
                                        onClicked: if (root.confirm("u" + modelData.id)) root.main.capture(modelData.name, modelData.id, modelData.only || 0)
                                    }
                                    PluginButton {
                                        text: busyThis ? root.t("opening") : (running ? root.t("close") : root.t("resume"))
                                        enabled: root.main !== null && (root.main.busy === "" || busyThis) && !root.main.capturing
                                        opacity: enabled ? 1 : 0.55
                                        accentColor: running ? plugin.theme.surface2 : plugin.theme.blue
                                        textColor: running ? plugin.theme.text : plugin.theme.crust
                                        onClicked: {
                                            if (busyThis) return;
                                            if (running) root.main.close(modelData.id);
                                            else root.resumeFromPanel(modelData);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // save composer
                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(6)
                    PluginInput {
                        id: newName
                        Layout.fillWidth: true
                        placeholderText: root.t("optional_name")
                        maximumLength: 80
                    }
                    PluginButton {
                        text: root.main && root.main.capturing ? root.t("saving") : root.t("save_all")
                        enabled: root.main !== null && !root.main.capturing && root.main.busy === ""
                        opacity: enabled ? 1 : 0.55
                        onClicked: if (root.main && root.main.capture(newName.text, "", 0, root.captureProfile())) newName.text = ""
                    }
                    PluginButton {
                        text: root.t("this_workspace")
                        enabled: root.main !== null && !root.main.capturing && root.main.busy === ""
                        opacity: enabled ? 1 : 0.55
                        onClicked: if (root.main && root.main.capture(newName.text, "", -1, root.captureProfile())) newName.text = ""
                    }
                }
            }

            // ------------------------------------------------ history tab
            ColumnLayout {
                visible: root.view === "list" && root.tab === "history"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: plugin.s(7)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(8)
                    PluginText {
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        text: root.t("history_desc")
                        font.pixelSize: plugin.s(10)
                        color: plugin.theme.subtext0
                    }
                    PluginButton {
                        visible: root.main !== null && root.main.history.length > 0
                        text: root.t(root.armed === "clear-history" ? "history_clear_confirm" : "history_clear")
                        onClicked: if (root.confirm("clear-history")) root.main.clearHistory()
                    }
                }

                Flickable {
                    id: historyFlick
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: historyCol.height
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                        width: plugin.s(4)
                        contentItem: Rectangle { color: plugin.theme.surface2; radius: plugin.s(2); implicitWidth: plugin.s(4) }
                        background: Item {}
                    }

                    Column {
                        id: historyCol
                        width: historyFlick.width - plugin.s(10)
                        spacing: plugin.s(6)

                        ColumnLayout {
                            visible: !root.main || root.main.history.length === 0
                            width: historyCol.width
                            spacing: plugin.s(6)
                            Item { Layout.fillWidth: true; Layout.preferredHeight: plugin.s(10) }
                            Item {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: plugin.s(50)
                                Layout.preferredHeight: plugin.s(50)
                                Rectangle { anchors.fill: parent; radius: width / 2; color: Qt.alpha(plugin.theme.surface1, 0.55) }
                                PluginIcon { anchors.centerIn: parent; text: "󰥔"; font.pixelSize: plugin.s(22); color: plugin.theme.subtext0 }
                            }
                            PluginText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                text: root.t("history_empty_title")
                                font.bold: true
                                font.pixelSize: plugin.s(13)
                            }
                            PluginText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                text: root.t("history_empty")
                                font.pixelSize: plugin.s(10)
                                color: plugin.theme.subtext0
                            }
                        }

                        Repeater {
                            model: root.main ? root.main.history : []
                            Rectangle {
                                id: historyRow
                                required property var modelData
                                readonly property string detailsText: root.historyDetails(modelData)
                                readonly property bool clickable: root.historyEntryFor(modelData.sessionId) !== null
                                readonly property color dotColor: modelData.ok === true ? plugin.theme.green
                                    : (modelData.canceled === true ? plugin.theme.peach
                                    : (Number(modelData.opened || 0) > 0 ? plugin.theme.peach : plugin.theme.red))
                                width: historyCol.width
                                height: histBody.implicitHeight + plugin.s(16)
                                radius: plugin.theme.borderRadius
                                color: Qt.alpha(histHover.hovered && clickable ? plugin.theme.surface1 : plugin.theme.surface0, plugin.theme.elementOpacity)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                HoverHandler { id: histHover }

                                RowLayout {
                                    id: histBody
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.leftMargin: plugin.s(10)
                                    anchors.rightMargin: plugin.s(8)
                                    anchors.topMargin: plugin.s(8)
                                    spacing: plugin.s(8)
                                    Rectangle {
                                        Layout.alignment: Qt.AlignTop
                                        Layout.topMargin: plugin.s(4)
                                        Layout.preferredWidth: plugin.s(7)
                                        Layout.preferredHeight: plugin.s(7)
                                        radius: plugin.s(4)
                                        color: historyRow.dotColor
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: plugin.s(1)
                                        PluginText {
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                            text: root.historyTitle(modelData)
                                            font.bold: true
                                            font.pixelSize: plugin.s(11)
                                        }
                                        PluginText {
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                            text: root.historyMeta(modelData)
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.subtext0
                                        }
                                        PluginText {
                                            Layout.fillWidth: true
                                            visible: detailsText !== ""
                                            wrapMode: Text.WordWrap
                                            text: detailsText
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.subtext0
                                        }
                                    }
                                    PluginIcon {
                                        visible: historyRow.clickable
                                        Layout.alignment: Qt.AlignVCenter
                                        text: "󰁔"
                                        font.pixelSize: plugin.s(12)
                                        color: plugin.theme.subtext0
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    enabled: historyRow.clickable
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const s = root.historyEntryFor(modelData.sessionId);
                                        if (s) root.openDetail(s.id);
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ------------------------------------------------ session overview
            ColumnLayout {
                visible: root.view === "detail" && root.tab === "sessions"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: plugin.s(7)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(6)
                    PluginButton {
                        text: "← " + root.t("back")
                        onClicked: { root.view = "list"; root.detailId = ""; root.armed = ""; }
                    }
                    Item { Layout.fillWidth: true }
                    PluginButton {
                        visible: root.detailSession !== null
                        text: root.t("edit")
                        enabled: root.main !== null && root.main.busy === "" && !root.main.capturing
                        opacity: enabled ? 1 : 0.5
                        onClicked: root.startEdit(root.detailSession)
                    }
                }

                // session vanished (deleted elsewhere)
                ColumnLayout {
                    visible: root.detailSession === null
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: plugin.s(6)
                    Item { Layout.fillHeight: true }
                    PluginIcon {
                        Layout.alignment: Qt.AlignHCenter
                        text: "󰋼"
                        font.pixelSize: plugin.s(26)
                        color: plugin.theme.subtext0
                    }
                    PluginText {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: root.t("session_not_found")
                        font.pixelSize: plugin.s(11)
                        color: plugin.theme.subtext0
                    }
                    Item { Layout.fillHeight: true }
                }

                Flickable {
                    id: detailFlick
                    visible: root.detailSession !== null
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: detailCol.height
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                        width: plugin.s(4)
                        contentItem: Rectangle { color: plugin.theme.surface2; radius: plugin.s(2); implicitWidth: plugin.s(4) }
                        background: Item {}
                    }

                    Column {
                        id: detailCol
                        width: detailFlick.width - plugin.s(10)
                        spacing: plugin.s(7)

                        // summary card
                        Rectangle {
                            id: summaryCard
                            readonly property var sess: root.detailSession
                            readonly property bool busyThis: root.main !== null && sess !== null && root.main.busy === sess.id
                            readonly property bool running: root.main !== null && sess !== null && root.main.isOpen(sess.id)
                            readonly property bool locked: root.main === null || (root.main.busy !== "" && !busyThis) || root.main.capturing
                            readonly property string profileLabel: sess && sess.profile && root.main ? root.main.profileName(sess.profile) : ""
                            readonly property var summary: { if (!sess) return null; void root.main.inspections; return root.inspectionSummary(sess.id); }
                            width: detailCol.width
                            height: summaryCol.implicitHeight + plugin.s(22)
                            radius: plugin.theme.borderRadius
                            color: Qt.alpha(plugin.theme.surface0, plugin.theme.elementOpacity)

                            ColumnLayout {
                                id: summaryCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.leftMargin: plugin.s(12)
                                anchors.rightMargin: plugin.s(12)
                                anchors.topMargin: plugin.s(11)
                                spacing: plugin.s(7)

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: plugin.s(9)
                                    Image {
                                        visible: plugin.setting("showIcons", true) !== false
                                        source: summaryCard.sess && root.main ? root.main.icon(summaryCard.sess) : ""
                                        sourceSize: Qt.size(plugin.s(34), plugin.s(34))
                                        Layout.preferredWidth: plugin.s(34)
                                        Layout.preferredHeight: plugin.s(34)
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: plugin.s(2)
                                        PluginText {
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                            text: summaryCard.sess ? summaryCard.sess.name : ""
                                            font.bold: true
                                            font.pixelSize: plugin.s(14)
                                        }
                                        PluginText {
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                            text: summaryCard.sess ? root.detailMeta(summaryCard.sess) : ""
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.subtext0
                                        }
                                    }
                                    Rectangle {
                                        visible: summaryCard.sess !== null && summaryCard.sess.auto === true
                                        implicitWidth: detailAutoBadge.implicitWidth + plugin.s(12)
                                        implicitHeight: plugin.s(18)
                                        radius: plugin.s(5)
                                        color: Qt.alpha(plugin.theme.peach, 0.18)
                                        PluginText {
                                            id: detailAutoBadge
                                            anchors.centerIn: parent
                                            text: root.t("badge_auto")
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.peach
                                        }
                                    }
                                    Rectangle {
                                        visible: summaryCard.profileLabel !== ""
                                        implicitWidth: detailProfBadge.implicitWidth + plugin.s(12)
                                        implicitHeight: plugin.s(18)
                                        radius: plugin.s(5)
                                        color: Qt.alpha(plugin.theme.mauve, 0.18)
                                        PluginText {
                                            id: detailProfBadge
                                            anchors.centerIn: parent
                                            text: summaryCard.profileLabel
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.mauve
                                        }
                                    }
                                }

                                // inspection summary
                                Rectangle {
                                    readonly property string state: summaryCard.summary ? summaryCard.summary.state : ""
                                    readonly property string msg: summaryCard.summary ? summaryCard.summary.text : ""
                                    visible: msg !== ""
                                    Layout.fillWidth: true
                                    implicitHeight: inspText.implicitHeight + plugin.s(10)
                                    radius: plugin.theme.borderRadius
                                    color: Qt.alpha(root.stateColor(state), 0.16)
                                    PluginText {
                                        id: inspText
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: plugin.s(9)
                                        anchors.rightMargin: plugin.s(9)
                                        wrapMode: Text.WordWrap
                                        font.pixelSize: plugin.s(9)
                                        color: root.stateColor(parent.state)
                                        text: parent.msg
                                    }
                                }

                                // dates
                                Flow {
                                    Layout.fillWidth: true
                                    spacing: plugin.s(12)
                                    visible: summaryCard.sess !== null
                                    PluginText {
                                        font.pixelSize: plugin.s(9)
                                        color: plugin.theme.subtext0
                                        text: root.tf("detail_created", { date: root.dateText(summaryCard.sess ? summaryCard.sess.createdAt : 0) })
                                        visible: summaryCard.sess !== null && !!summaryCard.sess.createdAt
                                    }
                                    PluginText {
                                        font.pixelSize: plugin.s(9)
                                        color: plugin.theme.subtext0
                                        text: root.tf("detail_updated", { date: root.dateText(summaryCard.sess ? summaryCard.sess.updatedAt : 0) })
                                        visible: summaryCard.sess !== null && !!summaryCard.sess.updatedAt
                                    }
                                    PluginText {
                                        font.pixelSize: plugin.s(9)
                                        color: plugin.theme.subtext0
                                        text: root.tf("detail_last_used", { date: root.dateText(summaryCard.sess ? summaryCard.sess.lastUsedAt : 0) })
                                        visible: summaryCard.sess !== null && !!summaryCard.sess.lastUsedAt
                                    }
                                }

                                // actions
                                Flow {
                                    Layout.fillWidth: true
                                    spacing: plugin.s(6)

                                    PluginButton {
                                        readonly property bool busyThis: summaryCard.busyThis
                                        text: busyThis ? root.t("opening") : root.t("resume")
                                        enabled: root.main !== null && !summaryCard.locked
                                        opacity: enabled ? 1 : 0.55
                                        accentColor: plugin.theme.blue
                                        textColor: plugin.theme.crust
                                        onClicked: root.resumeFromPanel(root.detailSession)
                                    }
                                    PluginButton {
                                        readonly property bool busyThis: summaryCard.busyThis
                                        visible: summaryCard.running || busyThis
                                        text: root.t(root.armed === "d-close-" + root.detailId ? "confirm" : "close_windows")
                                        enabled: !summaryCard.locked || busyThis
                                        opacity: enabled ? 1 : 0.55
                                        accentColor: plugin.theme.surface2
                                        textColor: plugin.theme.text
                                        onClicked: {
                                            if (!root.confirm("d-close-" + root.detailId)) return;
                                            if (root.main) root.main.close(root.detailId);
                                        }
                                    }
                                    PluginButton {
                                        text: root.t(root.armed === "u" + root.detailId ? "confirm" : "update")
                                        enabled: !summaryCard.locked
                                        opacity: enabled ? 1 : 0.55
                                        onClicked: {
                                            if (!root.confirm("u" + root.detailId)) return;
                                            if (root.main && root.detailSession) root.main.capture(root.detailSession.name, root.detailSession.id, root.detailSession.only || 0);
                                        }
                                    }
                                    PluginButton {
                                        text: root.t(root.armed === "d-dup-" + root.detailId ? "confirm_dup" : "duplicate")
                                        enabled: !summaryCard.locked
                                        opacity: enabled ? 1 : 0.55
                                        onClicked: {
                                            if (!root.confirm("d-dup-" + root.detailId)) return;
                                            root.duplicateSession(root.detailId);
                                        }
                                    }
                                    PluginButton {
                                        text: root.t(root.armed === "d-del-" + root.detailId ? "confirm_delete" : "delete")
                                        enabled: root.main !== null && root.main.busy !== root.detailId
                                        opacity: enabled ? 1 : 0.55
                                        accentColor: Qt.alpha(plugin.theme.red, 0.18)
                                        textColor: plugin.theme.red
                                        onClicked: {
                                            if (!root.confirm("d-del-" + root.detailId)) return;
                                            root.deleteSession(root.detailId);
                                        }
                                    }
                                }
                            }
                        }

                        // items grouped by workspace
                        Repeater {
                            model: root.detailSession ? root.detailRows(root.detailSession) : []
                            Item {
                                id: detailRow
                                required property var modelData
                                readonly property bool isHeader: modelData.type === "header"
                                readonly property var issue: isHeader ? null : root.detailIssue(root.detailId, modelData.index)
                                width: detailCol.width
                                height: isHeader ? plugin.s(24) : plugin.s(48)

                                RowLayout {
                                    visible: detailRow.isHeader
                                    anchors.fill: parent
                                    anchors.topMargin: plugin.s(4)
                                    spacing: plugin.s(6)
                                    Rectangle {
                                        Layout.preferredWidth: plugin.s(3)
                                        Layout.preferredHeight: plugin.s(13)
                                        radius: plugin.s(2)
                                        color: plugin.theme.blue
                                    }
                                    PluginText {
                                        text: root.workspaceLabel(detailRow.modelData.ws)
                                        font.bold: true
                                        font.pixelSize: plugin.s(10)
                                        color: plugin.theme.subtext1
                                    }
                                    PluginText {
                                        text: root.tf(root.wsCount(root.detailSession, detailRow.modelData.ws) === 1 ? "items_count_one" : "items_count", { n: root.wsCount(root.detailSession, detailRow.modelData.ws) })
                                        font.pixelSize: plugin.s(9)
                                        color: plugin.theme.subtext0
                                    }
                                }

                                Rectangle {
                                    visible: !detailRow.isHeader
                                    anchors.fill: parent
                                    radius: plugin.theme.borderRadius
                                    color: detailRow.issue
                                        ? Qt.alpha(detailRow.issue.error === "unavailable" ? plugin.theme.peach : plugin.theme.red, 0.14)
                                        : Qt.alpha(plugin.theme.surface0, plugin.theme.elementOpacity)
                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: plugin.s(10)
                                        anchors.rightMargin: plugin.s(9)
                                        spacing: plugin.s(8)
                                        Image {
                                            visible: plugin.setting("showIcons", true) !== false
                                            source: root.main && detailRow.modelData.item ? root.main.appIcon(detailRow.modelData.item.app || root.main.appFromCmd(detailRow.modelData.item.cmd)) : ""
                                            sourceSize: Qt.size(plugin.s(24), plugin.s(24))
                                            Layout.preferredWidth: plugin.s(24)
                                            Layout.preferredHeight: plugin.s(24)
                                        }
                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 0
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: plugin.s(6)
                                                PluginText {
                                                    Layout.fillWidth: true
                                                    elide: Text.ElideRight
                                                    text: detailRow.modelData.item ? (detailRow.modelData.item.app || root.main.appFromCmd(detailRow.modelData.item.cmd)) : ""
                                                    font.bold: true
                                                    font.pixelSize: plugin.s(11)
                                                }
                                                Rectangle {
                                                    implicitWidth: itemWsBadge.implicitWidth + plugin.s(10)
                                                    implicitHeight: plugin.s(15)
                                                    radius: plugin.s(4)
                                                    color: plugin.theme.surface2
                                                    PluginText {
                                                        id: itemWsBadge
                                                        anchors.centerIn: parent
                                                        text: "WS " + (detailRow.modelData.item ? (Number(detailRow.modelData.item.ws) || 1) : 1)
                                                        font.pixelSize: plugin.s(9)
                                                        color: plugin.theme.subtext0
                                                    }
                                                }
                                            }
                                            PluginText {
                                                Layout.fillWidth: true
                                                elide: Text.ElideRight
                                                text: detailRow.modelData.item ? detailRow.modelData.item.cmd : ""
                                                font.pixelSize: plugin.s(9)
                                                color: plugin.theme.subtext0
                                            }
                                            PluginText {
                                                Layout.fillWidth: true
                                                visible: detailRow.issue !== null
                                                elide: Text.ElideRight
                                                text: detailRow.issue ? root.issueText(detailRow.issue.error) : ""
                                                font.pixelSize: plugin.s(9)
                                                color: detailRow.issue && detailRow.issue.error === "unavailable" ? plugin.theme.peach : plugin.theme.red
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Item { width: 1; height: plugin.s(2) }
                    }
                }
            }

            // ------------------------------------------------ session editor
            ColumnLayout {
                visible: root.view === "edit" && root.draft !== null
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: plugin.s(7)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(6)
                    PluginButton {
                        text: "← " + root.t("cancel")
                        enabled: !root.editSaving
                        onClicked: root.cancelEdit()
                    }
                    Item { Layout.fillWidth: true }
                    PluginText {
                        text: root.draft && root.draft.id ? root.t("edit_existing") : root.t("edit_new")
                        font.pixelSize: plugin.s(9)
                        color: plugin.theme.subtext0
                    }
                }

                Flickable {
                    id: editFlick
                    visible: root.draft !== null
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: editCol.height
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                        width: plugin.s(4)
                        contentItem: Rectangle { color: plugin.theme.surface2; radius: plugin.s(2); implicitWidth: plugin.s(4) }
                        background: Item {}
                    }

                    ColumnLayout {
                        id: editCol
                        width: editFlick.width - plugin.s(10)
                        spacing: plugin.s(7)

                        PluginText {
                            text: root.t("edit_name_label")
                            font.pixelSize: plugin.s(9)
                            color: plugin.theme.subtext0
                        }
                        PluginInput {
                            id: editNameInput
                            Layout.fillWidth: true
                            placeholderText: root.t("edit_name_placeholder")
                            maximumLength: 80
                            onTextEdited: root.updateDraftField("name", text)
                        }

                        PluginText {
                            text: root.t("edit_profile_label")
                            font.pixelSize: plugin.s(9)
                            color: plugin.theme.subtext0
                        }
                        PluginDropdown {
                            id: profileDrop
                            Layout.fillWidth: true
                            Layout.preferredHeight: plugin.s(32)
                            options: root.profileOptions
                            values: root.profileIds
                            onSelected: function(index) {
                                root.setDraftProfile(root.profileIds[index] || "");
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.topMargin: plugin.s(4)
                            spacing: plugin.s(6)
                            PluginText {
                                Layout.fillWidth: true
                                text: root.t("edit_items_label")
                                font.pixelSize: plugin.s(9)
                                color: plugin.theme.subtext0
                            }
                            PluginButton {
                                text: root.t("edit_add_item")
                                enabled: root.draft !== null && root.draft.items.length < 100 && !root.editSaving
                                onClicked: root.addDraftItem()
                            }
                        }

                        Repeater {
                            model: root.draft ? root.draft.items : []
                            Rectangle {
                                id: itemRow
                                required property int index
                                required property var modelData
                                readonly property string liveCmd: {
                                    void root.editRev;
                                    const list = root.draft && root.draft.items ? root.draft.items : [];
                                    return list[index] ? String(list[index].cmd || "") : "";
                                }
                                readonly property string liveApp: {
                                    void root.editRev;
                                    const list = root.draft && root.draft.items ? root.draft.items : [];
                                    return list[index] ? String(list[index].app || "") : "";
                                }
                                readonly property bool hasIssue: root.draftItemIssue(index)
                                onModelDataChanged: {
                                    if (itemCmdInput) itemCmdInput.text = modelData ? String(modelData.cmd || "") : "";
                                    if (itemAppInput) itemAppInput.text = modelData ? String(modelData.app || "") : "";
                                }
                                Layout.fillWidth: true
                                implicitHeight: itemCol.implicitHeight + plugin.s(16)
                                radius: plugin.theme.borderRadius
                                color: hasIssue ? Qt.alpha(plugin.theme.red, 0.12) : Qt.alpha(plugin.theme.surface0, plugin.theme.elementOpacity)

                                ColumnLayout {
                                    id: itemCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.leftMargin: plugin.s(10)
                                    anchors.rightMargin: plugin.s(10)
                                    anchors.topMargin: plugin.s(8)
                                    spacing: plugin.s(6)

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: plugin.s(6)
                                        Image {
                                            visible: plugin.setting("showIcons", true) !== false
                                            source: root.main ? root.main.appIcon(itemRow.liveApp || root.main.appFromCmd(itemRow.liveCmd)) : ""
                                            sourceSize: Qt.size(plugin.s(22), plugin.s(22))
                                            Layout.preferredWidth: plugin.s(22)
                                            Layout.preferredHeight: plugin.s(22)
                                        }
                                        PluginText {
                                            Layout.fillWidth: true
                                            text: root.tf("edit_item_number", { n: itemRow.index + 1 })
                                            font.bold: true
                                            font.pixelSize: plugin.s(11)
                                        }
                                        PluginText {
                                            text: root.t("edit_ws_label")
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.subtext0
                                        }
                                        PluginNumber {
                                            Layout.preferredWidth: plugin.s(92)
                                            Layout.preferredHeight: plugin.s(28)
                                            from: 1
                                            to: 99
                                            stepSize: 1
                                            decimals: 0
                                            value: itemRow.modelData ? (Number(itemRow.modelData.ws) || 1) : 1
                                            enabled: !root.editSaving
                                            onTriggered: root.updateDraftItem(itemRow.index, "ws", Math.max(1, Math.min(99, Math.round(value))))
                                        }
                                        PluginIconButton {
                                            icon: "󰆴"
                                            accentColor: plugin.theme.surface1
                                            Layout.preferredWidth: plugin.s(28)
                                            Layout.preferredHeight: plugin.s(28)
                                            enabled: root.draft !== null && root.draft.items.length > 1 && !root.editSaving
                                            onClicked: root.removeDraftItem(itemRow.index)
                                        }
                                    }

                                    PluginInput {
                                        id: itemCmdInput
                                        Layout.fillWidth: true
                                        placeholderText: root.t("edit_cmd_placeholder")
                                        maximumLength: root.main ? root.main.maxCmdLength : 4096
                                        Component.onCompleted: text = itemRow.modelData ? String(itemRow.modelData.cmd || "") : ""
                                        enabled: !root.editSaving
                                        borderColor: itemRow.hasIssue ? plugin.theme.red : Qt.alpha(plugin.theme.surface2, 0.6)
                                        onTextEdited: root.updateDraftItem(itemRow.index, "cmd", text)
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: plugin.s(6)
                                        PluginInput {
                                            id: itemAppInput
                                            Layout.fillWidth: true
                                            placeholderText: root.t("edit_app_placeholder")
                                            maximumLength: 64
                                            Component.onCompleted: text = itemRow.modelData ? String(itemRow.modelData.app || "") : ""
                                            enabled: !root.editSaving
                                            onTextEdited: root.updateDraftItem(itemRow.index, "app", text)
                                        }
                                        PluginText {
                                            Layout.preferredWidth: plugin.s(150)
                                            wrapMode: Text.WordWrap
                                            text: root.t("edit_app_hint")
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.subtext0
                                        }
                                    }

                                    PluginText {
                                        Layout.fillWidth: true
                                        visible: itemRow.hasIssue
                                        wrapMode: Text.WordWrap
                                        text: itemRow.hasIssue ? root.editError : ""
                                        font.pixelSize: plugin.s(9)
                                        color: plugin.theme.red
                                    }
                                }
                            }
                        }

                        PluginText {
                            Layout.fillWidth: true
                            visible: root.editError !== "" && root.editErrorIndex < 0
                            wrapMode: Text.WordWrap
                            text: root.editError
                            font.pixelSize: plugin.s(10)
                            color: plugin.theme.red
                        }

                        PluginText {
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                            text: root.t("edit_help")
                            font.pixelSize: plugin.s(9)
                            color: plugin.theme.subtext0
                        }

                        Item { Layout.fillWidth: true; Layout.preferredHeight: plugin.s(2) }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(6)
                    Item { Layout.fillWidth: true }
                    PluginButton {
                        text: root.t("cancel")
                        enabled: !root.editSaving
                        onClicked: root.cancelEdit()
                    }
                    PluginButton {
                        text: root.editSaving ? root.t("saving") : root.t("save_changes")
                        enabled: root.main !== null && !root.editSaving && !root.main.capturing && root.main.busy === ""
                        opacity: enabled ? 1 : 0.55
                        accentColor: plugin.theme.blue
                        textColor: plugin.theme.crust
                        onClicked: root.saveEdit()
                    }
                }
            }

            // ------------------------------------------------ profiles
            ColumnLayout {
                visible: root.view === "profiles"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: plugin.s(7)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(6)
                    PluginButton {
                        text: "← " + root.t("back")
                        onClicked: {
                            root.view = "list";
                            root.renameProfileId = "";
                            root.setProfileInput("");
                            root.profileError = "";
                            root.armed = "";
                        }
                    }
                }

                PluginText {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    text: root.t("profile_desc")
                    font.pixelSize: plugin.s(10)
                    color: plugin.theme.subtext0
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(6)
                    PluginInput {
                        id: profileInputField
                        Layout.fillWidth: true
                        placeholderText: root.t("profile_name_placeholder")
                        maximumLength: 40
                        Component.onCompleted: text = root.profileInput
                        onTextEdited: {
                            root.profileInput = text;
                            root.profileError = "";
                        }
                        onAccepted: root.profileAddOrRename()
                    }
                    PluginButton {
                        text: root.renameProfileId !== "" ? root.t("profile_save_name") : root.t("profile_add")
                        enabled: root.main !== null && (root.renameProfileId !== "" || root.main.profiles.length < 50)
                        opacity: enabled ? 1 : 0.55
                        accentColor: plugin.theme.blue
                        textColor: plugin.theme.crust
                        onClicked: root.profileAddOrRename()
                    }
                    PluginButton {
                        visible: root.renameProfileId !== ""
                        text: root.t("cancel")
                        onClicked: root.cancelRenameProfile()
                    }
                }

                PluginText {
                    Layout.fillWidth: true
                    visible: root.profileError !== ""
                    wrapMode: Text.WordWrap
                    text: root.profileError
                    font.pixelSize: plugin.s(10)
                    color: plugin.theme.red
                }

                Flickable {
                    id: profilesFlick
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: profilesCol.height
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                        width: plugin.s(4)
                        contentItem: Rectangle { color: plugin.theme.surface2; radius: plugin.s(2); implicitWidth: plugin.s(4) }
                        background: Item {}
                    }

                    Column {
                        id: profilesCol
                        width: profilesFlick.width - plugin.s(10)
                        spacing: plugin.s(6)

                        ColumnLayout {
                            visible: !root.main || root.main.profiles.length === 0
                            width: profilesCol.width
                            spacing: plugin.s(6)
                            Item { Layout.fillWidth: true; Layout.preferredHeight: plugin.s(8) }
                            PluginIcon {
                                Layout.alignment: Qt.AlignHCenter
                                text: "󰒓"
                                font.pixelSize: plugin.s(22)
                                color: plugin.theme.subtext0
                            }
                            PluginText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                text: root.t("profile_empty_title")
                                font.bold: true
                                font.pixelSize: plugin.s(12)
                            }
                            PluginText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                text: root.t("profile_empty")
                                font.pixelSize: plugin.s(10)
                                color: plugin.theme.subtext0
                            }
                        }

                        Repeater {
                            model: root.main ? root.main.profiles : []
                            Rectangle {
                                id: profileRow
                                required property var modelData
                                readonly property int usedCount: root.main ? root.main.sessions.filter(function(s) { return s.profile === modelData.id; }).length : 0
                                readonly property string confirmKey: "p-del-" + modelData.id
                                width: profilesCol.width
                                height: profRowLayout.implicitHeight + plugin.s(16)
                                radius: plugin.theme.borderRadius
                                color: Qt.alpha(profHover.hovered ? plugin.theme.surface1 : plugin.theme.surface0, plugin.theme.elementOpacity)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                HoverHandler { id: profHover }

                                RowLayout {
                                    id: profRowLayout
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.leftMargin: plugin.s(10)
                                    anchors.rightMargin: plugin.s(8)
                                    anchors.topMargin: plugin.s(8)
                                    spacing: plugin.s(7)
                                    Rectangle {
                                        Layout.preferredWidth: plugin.s(26)
                                        Layout.preferredHeight: plugin.s(26)
                                        radius: plugin.theme.borderRadius
                                        color: Qt.alpha(plugin.theme.mauve, 0.16)
                                        PluginIcon {
                                            anchors.centerIn: parent
                                            text: "󰓎"
                                            font.pixelSize: plugin.s(13)
                                            color: plugin.theme.mauve
                                        }
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 0
                                        PluginText {
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                            text: profileRow.modelData.name
                                            font.bold: true
                                            font.pixelSize: plugin.s(12)
                                        }
                                        PluginText {
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                            text: root.tf(profileRow.usedCount === 1 ? "profile_usage_one" : "profile_usage", { n: profileRow.usedCount })
                                            font.pixelSize: plugin.s(9)
                                            color: plugin.theme.subtext0
                                        }
                                    }
                                    PluginButton {
                                        text: root.t("profile_rename")
                                        onClicked: root.startRenameProfile(profileRow.modelData)
                                    }
                                    PluginButton {
                                        text: root.t(root.armed === profileRow.confirmKey ? "confirm_delete" : "delete")
                                        accentColor: Qt.alpha(plugin.theme.red, 0.18)
                                        textColor: plugin.theme.red
                                        onClicked: {
                                            if (root.confirm(profileRow.confirmKey)) root.deleteProfile(profileRow.modelData.id);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ------------------------------------------------ import / export
            ColumnLayout {
                visible: root.view === "list" && root.tab === "transfer"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: plugin.s(7)

                Flickable {
                    id: transferFlick
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: transferCol.height
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                        width: plugin.s(4)
                        contentItem: Rectangle { color: plugin.theme.surface2; radius: plugin.s(2); implicitWidth: plugin.s(4) }
                        background: Item {}
                    }

                    ColumnLayout {
                        id: transferCol
                        width: transferFlick.width - plugin.s(10)
                        spacing: plugin.s(8)

                        PluginText {
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                            text: root.t("transfer_desc")
                            font.pixelSize: plugin.s(10)
                            color: plugin.theme.subtext0
                        }

                        // export card
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: exportCol.implicitHeight + plugin.s(22)
                            radius: plugin.theme.borderRadius
                            color: Qt.alpha(plugin.theme.surface0, plugin.theme.elementOpacity)
                            ColumnLayout {
                                id: exportCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.leftMargin: plugin.s(12)
                                anchors.rightMargin: plugin.s(12)
                                anchors.topMargin: plugin.s(11)
                                spacing: plugin.s(6)

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: plugin.s(7)
                                    PluginIcon {
                                        text: "󰑕"
                                        font.pixelSize: plugin.s(14)
                                        color: plugin.theme.blue
                                    }
                                    PluginText {
                                        Layout.fillWidth: true
                                        text: root.t("export_title")
                                        font.bold: true
                                        font.pixelSize: plugin.s(12)
                                    }
                                }
                                PluginText {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: root.t("export_desc")
                                    font.pixelSize: plugin.s(9)
                                    color: plugin.theme.subtext0
                                }
                                PluginInput {
                                    id: exportPathInput
                                    Layout.fillWidth: true
                                    placeholderText: "~/project-sessions-backup.json"
                                    maximumLength: 1024
                                    Component.onCompleted: text = root.exportPath
                                    onTextEdited: {
                                        root.exportPath = text;
                                        root.exportArmed = false;
                                        if (root.armed === "export") root.armed = "";
                                    }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: plugin.s(6)
                                    Item { Layout.fillWidth: true }
                                    PluginButton {
                                        text: root.main && root.main.exporting ? root.t("exporting")
                                            : (root.exportArmed ? root.t("confirm_overwrite") : root.t("export_action"))
                                        enabled: root.main !== null && !root.main.importing && !root.main.exporting
                                        opacity: enabled ? 1 : 0.55
                                        accentColor: root.exportArmed ? Qt.alpha(plugin.theme.peach, 0.28) : plugin.theme.blue
                                        textColor: root.exportArmed ? plugin.theme.peach : plugin.theme.crust
                                        onClicked: {
                                            if (root.exportArmed) root.runExport(true);
                                            else root.runExport(false);
                                        }
                                    }
                                }
                            }
                        }

                        // import card
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: importCol.implicitHeight + plugin.s(22)
                            radius: plugin.theme.borderRadius
                            color: Qt.alpha(plugin.theme.surface0, plugin.theme.elementOpacity)
                            ColumnLayout {
                                id: importCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.leftMargin: plugin.s(12)
                                anchors.rightMargin: plugin.s(12)
                                anchors.topMargin: plugin.s(11)
                                spacing: plugin.s(6)

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: plugin.s(7)
                                    PluginIcon {
                                        text: "󰑖"
                                        font.pixelSize: plugin.s(14)
                                        color: plugin.theme.green
                                    }
                                    PluginText {
                                        Layout.fillWidth: true
                                        text: root.t("import_title")
                                        font.bold: true
                                        font.pixelSize: plugin.s(12)
                                    }
                                }
                                PluginText {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: root.t("import_desc")
                                    font.pixelSize: plugin.s(9)
                                    color: plugin.theme.subtext0
                                }
                                PluginInput {
                                    id: importPathInput
                                    Layout.fillWidth: true
                                    placeholderText: "~/project-sessions-backup.json"
                                    maximumLength: 1024
                                    Component.onCompleted: text = root.importPath
                                    onTextEdited: root.importPath = text
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: plugin.s(6)
                                    Item { Layout.fillWidth: true }
                                    PluginButton {
                                        text: root.main && root.main.importing ? root.t("importing") : root.t("import_action")
                                        enabled: root.main !== null && !root.main.importing && !root.main.exporting
                                        opacity: enabled ? 1 : 0.55
                                        accentColor: plugin.theme.green
                                        textColor: plugin.theme.crust
                                        onClicked: root.runImport()
                                    }
                                }
                            }
                        }

                        // transfer feedback
                        Rectangle {
                            readonly property color msgColor: root.transferColor(root.transferKind)
                            visible: root.transferMsg !== ""
                            Layout.fillWidth: true
                            implicitHeight: transferMsgText.implicitHeight + plugin.s(16)
                            radius: plugin.theme.borderRadius
                            color: Qt.alpha(msgColor, 0.16)
                            PluginText {
                                id: transferMsgText
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.leftMargin: plugin.s(10)
                                anchors.rightMargin: plugin.s(10)
                                anchors.topMargin: plugin.s(8)
                                wrapMode: Text.WordWrap
                                text: root.transferMsg
                                font.pixelSize: plugin.s(10)
                                color: parent.msgColor
                            }
                        }

                        Item { Layout.fillWidth: true; Layout.preferredHeight: plugin.s(2) }
                    }
                }
            }
        }
    }
}
