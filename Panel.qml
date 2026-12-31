import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import qs.sdk

PluginWindow {
    id: root

    property var draft: null   // session being edited
    readonly property var main: plugin ? plugin.main : null

    function edit(s) { draft = JSON.parse(JSON.stringify(s)); }
    // toda mudança é salva na hora, mesmo se o painel fechar
    function store() { if (main && draft) main.upsert(draft); }
    function change(fn) {
        const d = JSON.parse(JSON.stringify(draft));
        fn(d);
        draft = d;
        store();
    }

    layer: "overlay"
    exclusiveZone: 0   // stop at the edge of the bar
    screen: main && main.clickScreen ? main.clickScreen : Quickshell.screens[0]

    readonly property string bar: plugin.shell.barPosition
    readonly property real gap: plugin.s(plugin.setting("gap", 6))
    // centre the card on the icon, kept inside the screen
    function along(at, size, space) {
        return at < 0 ? (space - size) / 2 : Math.max(gap, Math.min(at - size / 2, space - size - gap));
    }
    anchors { top: true; bottom: true; left: true; right: true }
    WlrLayershell.namespace: "project-sessions"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    BackgroundEffect.blurRegion: plugin.setting("blur", true) ? blurArea : null

    Region { id: blurArea; item: card; radius: card.radius }
    Shortcut { sequence: "Escape"; onActivated: root.close() }
    MouseArea { anchors.fill: parent; onClicked: root.close() }

    Rectangle {
        id: card
        x: root.bar === "left" ? root.gap : root.bar === "right" ? parent.width - width - root.gap
           : root.along(root.main ? root.main.clickAt.x : -1, width, parent.width)
        y: root.bar === "top" ? root.gap : root.bar === "bottom" ? parent.height - height - root.gap
           : root.along(root.main ? root.main.clickAt.y : -1, height, parent.height)
        width: plugin.s(plugin.setting("panelWidth", 500))
        height: plugin.s(440)
        radius: plugin.s(18)
        color: Qt.alpha(plugin.theme.base, plugin.setting("opacity", 60) / 100)
        border.color: Qt.alpha(plugin.theme.text, 0.12)

        MouseArea { anchors.fill: parent }   // clicks inside do not close

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: plugin.s(14)
            spacing: plugin.s(8)

            PluginText {
                text: root.draft ? "Edit save" : "Project Sessions"
                font.bold: true
            }

            PluginInput {
                Layout.fillWidth: true
                visible: root.draft !== null
                text: root.draft ? root.draft.name : ""
                placeholderText: "Name"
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

                    Repeater {
                        model: root.draft || !root.main ? [] : root.main.sessions
                        RowLayout {
                            required property var modelData
                            width: rows.width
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
                                text: root.main.busy === modelData.id ? "Opening…" : running ? "Close" : "Resume"
                                onClicked: {
                                    if (running) return root.main.close(modelData.id);
                                    root.main.open(modelData.id);
                                    if (plugin.setting("closeOnResume", true)) root.close();
                                }
                            }
                            PluginButton { text: "Update"; onClicked: root.main.capture(modelData.name, modelData.id, modelData.only || 0) }
                            PluginButton { text: "Edit"; onClicked: root.edit(modelData) }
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
                                placeholderText: "Command, e.g. code ~/site"
                                onTextEdited: { root.draft.items[index].cmd = text; root.draft.items[index].key = ""; root.store(); }
                            }
                            PluginNumber {
                                from: 1
                                to: 20
                                value: modelData.ws
                                onTriggered: { root.draft.items[index].ws = value; root.store(); }
                            }
                            PluginButton {
                                text: "✕"
                                onClicked: root.change(d => d.items.splice(index, 1))
                            }
                        }
                    }
                }
            }

            RowLayout {
                visible: root.draft === null
                PluginInput {
                    id: newName
                    Layout.fillWidth: true
                    placeholderText: "Save name (optional)"
                }
                PluginButton {
                    text: "Save all"
                    onClicked: if (root.main) { root.main.capture(newName.text, "", 0); newName.text = ""; }
                }
                PluginButton {
                    text: "This workspace"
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
                    text: "+ App"
                    onClicked: root.change(d => d.items.push({ cmd: "", ws: 1 }))
                }
                PluginButton {
                    text: "Delete"
                    onClicked: { root.main.remove(root.draft.id); root.draft = null; }
                }
                Item { Layout.fillWidth: true }
                PluginButton { text: "Back"; onClicked: root.draft = null }
            }
        }
    }
}
