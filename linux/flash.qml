// One-shot flash for the double-tap-Alt quick answer: a tiny black badge, white text, top-right of the
// focused monitor, for a set time, then it quits itself. quickask.py launches it with the answer in
// SCREENASK_FLASH and the milliseconds in SCREENASK_MS. No keyboard focus, clicks pass through.
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

ShellRoot {
    id: root
    property string text: Quickshell.env("SCREENASK_FLASH") || ""
    property int ms: parseInt(Quickshell.env("SCREENASK_MS") || "1000") || 1000

    function focusedScreen() {
        const name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
        const screens = Quickshell.screens
        for (let i = 0; i < screens.length; i++)
            if (screens[i].name === name)
                return screens[i]
        return screens[0]
    }

    PanelWindow {
        id: win
        screen: root.focusedScreen()
        visible: true
        color: "transparent"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "screenask-flash"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region {}  // nothing clickable: clicks pass through
        anchors { top: true; right: true }
        margins { top: 10; right: 10 }
        implicitWidth: badge.width
        implicitHeight: badge.height

        Rectangle {
            id: badge
            readonly property int pad: 5
            width: Math.max(26, label.implicitWidth + pad * 2)
            height: Math.max(26, label.implicitHeight + pad * 2)
            radius: 7
            color: "#000000"  // solid card; the 50% opacity below keeps it discreet
            opacity: 0.5

            Text {
                id: label
                anchors.centerIn: parent
                width: Math.min(implicitWidth, 200)
                text: root.text
                textFormat: Text.PlainText  // never interpret AI/screen text as markup
                color: "#ffffff"
                horizontalAlignment: Text.AlignHCenter
                font.bold: true
                font.pixelSize: 13
                wrapMode: Text.Wrap
                maximumLineCount: 4
                elide: Text.ElideRight
            }
        }
    }

    Timer { running: true; interval: root.ms; onTriggered: Qt.quit() }
}
