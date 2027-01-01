import QtQuick
import qs.sdk

BarFace {
    id: root
    tooltip: plugin.t("title") + " · " + plugin.t("face_tooltip")
    onClicked: root.togglePopup("sessions")
    onRightClicked: if (root.plugin && root.plugin.main) root.plugin.main.quickResume("last")

    PluginIcon {
        text: "󰉋"
        font.pixelSize: root.s(14)
    }
}
