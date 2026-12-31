import QtQuick
import Quickshell
import qs.sdk

BarFace {
    id: root
    tooltip: "Project Sessions"
    onClicked: {
        if (plugin.main) {
            plugin.main.clickAt = root.mapToItem(null, root.width / 2, root.height / 2);
            plugin.main.clickScreen = root.QsWindow.window ? root.QsWindow.window.screen : null;
        }
        plugin.windows.toggle("sessions");
    }

    PluginIcon {
        text: "󰉋"
        font.pixelSize: root.s(14)
    }
}
