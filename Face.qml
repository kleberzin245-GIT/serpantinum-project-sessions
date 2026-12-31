import QtQuick
import qs.sdk

BarFace {
    id: root
    tooltip: plugin.t("title")
    onClicked: root.togglePopup("sessions")

    PluginIcon {
        text: "󰉋"
        font.pixelSize: root.s(14)
    }
}
