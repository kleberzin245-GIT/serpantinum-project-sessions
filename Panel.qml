import QtQuick
import QtQuick.Layouts
import qs.sdk

Popup {
    id: root

    property var draft: null     // save being edited
    property string armed: ""    // action waiting for a second click
    readonly property var main: plugin ? plugin.main : null

    function edit(s) { draft = JSON.parse(JSON.stringify(s)); }
    function store() { if (main && draft) main.upsert(draft); }
    function change(fn) {
        const d = JSON.parse(JSON.stringify(draft));
        fn(d);
        draft = d;
        store();
    }
    // true on the second click
    function confirmed(key) {
        if (armed === key) { armed = ""; return true; }
        armed = key;
        disarm.restart();
        return false;
    }
    Timer { id: disarm; interval: 3000; onTriggered: root.armed = "" }

    PluginCard {
        anchors.fill: parent
        baseColor: plugin.theme.base
        radius: plugin.theme.borderRadius

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: plugin.s(14)
            spacing: plugin.s(8)

            PluginText {
                text: plugin.t(root.draft ? "edit_title" : "title")
                font.bold: true
            }
            PluginInput {
                Layout.fillWidth: true
                visible: root.draft !== null
                text: root.draft ? root.draft.name : ""
                placeholderText: plugin.t("name")
                onTextEdited: { root.draft.name = text; root.store(); }
            }
            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentHeight: rows.height

                Column {
                    id: rows
                    width: parent.width
                    spacing: plugin.s(6)

                    PluginText {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        visible: !root.draft && root.main !== null && root.main.sessions.length === 0
                        text: plugin.t("empty")
                    }
                    Repeater {
                        model: root.draft || !root.main ? [] : root.main.sessions
                        PluginCard {
                            required property var modelData
                            width: rows.width
                            height: plugin.s(52)
                            RowLayout {
                                anchors.fill: parent
                                anchors.margins: plugin.s(8)
                                Image {
                                    visible: plugin.setting("showIcons", true)
                                    source: root.main.icon(modelData)
                                    sourceSize: Qt.size(plugin.s(28), plugin.s(28))
                                }
                                PluginText {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    text: modelData.name + (modelData.only ? "  · WS " + modelData.only : "")
                                }
                                PluginButton {
                                    readonly property bool running: root.main.opened && root.main.isOpen(modelData.id)
                                    text: plugin.t(root.main.busy === modelData.id ? "opening" : running ? "close" : "resume")
                                    onClicked: {
                                        if (running) return root.main.close(modelData.id);
                                        root.main.open(modelData.id);
                                        if (plugin.setting("closeOnResume", true)) root.close();
                                    }
                                }
                                PluginButton {
                                    text: plugin.t(root.armed === "u" + modelData.id ? "confirm" : "update")
                                    onClicked: if (root.confirmed("u" + modelData.id)) root.main.capture(modelData.name, modelData.id, modelData.only || 0)
                                }
                                PluginButton { text: plugin.t("edit"); onClicked: root.edit(modelData) }
                            }
                        }
                    }
                    Repeater {
                        model: root.draft ? root.draft.items : []
                        RowLayout {
                            required property var modelData
                            required property int index
                            width: rows.width
                            PluginInput {
                                Layout.fillWidth: true
                                text: modelData.cmd
                                placeholderText: plugin.t("command")
                                onTextEdited: { root.draft.items[index].cmd = text; root.draft.items[index].key = ""; root.store(); }
                            }
                            PluginNumber {
                                from: 1
                                to: 20
                                value: modelData.ws
                                onTriggered: { root.draft.items[index].ws = value; root.store(); }
                            }
                            PluginIconButton { icon: "󰅖"; onClicked: root.change(d => d.items.splice(index, 1)) }
                        }
                    }
                }
            }
            RowLayout {
                visible: root.draft === null
                PluginInput {
                    id: newName
                    Layout.fillWidth: true
                    placeholderText: plugin.t("optional_name")
                }
                PluginButton {
                    text: plugin.t("save_all")
                    onClicked: if (root.main) { root.main.capture(newName.text, "", 0); newName.text = ""; }
                }
                PluginButton {
                    text: plugin.t("this_workspace")
                    onClicked: {
                        if (!root.main || !plugin.compositor) return;
                        root.main.capture(newName.text, "", plugin.compositor.activeWorkspace + 1);
                        newName.text = "";
                    }
                }
            }
            RowLayout {
                visible: root.draft !== null
                PluginButton {
                    text: plugin.t("add_app")
                    onClicked: root.change(d => d.items.push({ cmd: "", ws: 1 }))
                }
                PluginButton {
                    text: plugin.t(root.armed === "delete" ? "confirm" : "delete")
                    onClicked: if (root.confirmed("delete")) { root.main.remove(root.draft.id); root.draft = null; }
                }
                Item { Layout.fillWidth: true }
                PluginButton { text: plugin.t("back"); onClicked: root.draft = null }
            }
        }
    }
}
