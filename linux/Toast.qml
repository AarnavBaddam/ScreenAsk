// ScreenAsk's own notification: any of 9 spots on the focused monitor, for a chosen time.
// It ignores clicks, so a centered one never blocks what's under it, and Watch paints it out of its screenshots.
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: win
    property var app
    property var queue: []
    property string message: ""
    property string position: "topRight"

    visible: false
    color: "transparent"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "screenask-toast"
    mask: Region {}  // nothing clickable: clicks pass through
    anchors {
        top: ["topLeft", "top", "topRight"].includes(position)
        bottom: ["bottomLeft", "bottom", "bottomRight"].includes(position)
        left: ["topLeft", "left", "bottomLeft"].includes(position)
        right: ["topRight", "right", "bottomRight"].includes(position)
    }
    margins { top: 16; bottom: 16; left: 16; right: 16 }
    implicitWidth: card.width
    implicitHeight: card.height

    // Shows answers one after another, each for its full time, so none is missed.
    function enqueue(text, position, seconds) {
        queue.push({ text: text, position: position, seconds: seconds })
        if (!visible) showNext()
    }

    function showNext() {
        if (queue.length) show(queue.shift())
    }

    // Shows one now, replacing whatever is up (Settings' Preview uses this directly).
    function show(item) {
        fadeOut.stop()
        if (!visible) screen = app.focusedScreen()
        message = item.text
        position = item.position
        card.opacity = 0
        visible = true
        fadeIn.restart()
        hold.interval = item.seconds * 1000
        hold.restart()
        app.send({ t: "toastShown" })  // the backend plays the sound
    }

    function clear() {
        queue = []
        hold.stop()
        fadeIn.stop()
        fadeOut.stop()
        visible = false
    }

    Card {
        id: card
        width: 340
        height: row.implicitHeight + 24
        opacity: 0

        Row {
            id: row
            x: 12
            y: 12
            width: parent.width - 24
            spacing: 10
            Image {
                source: Qt.resolvedUrl("icon.svg")
                width: 28
                height: 28
                sourceSize: Qt.size(56, 56)
            }
            Column {
                width: parent.width - 38
                spacing: 2
                Label { text: "ScreenAsk"; font.bold: true; font.pixelSize: 14 }
                Label {
                    width: parent.width
                    text: win.message
                    font.pixelSize: 13
                    wrapMode: Text.Wrap
                    maximumLineCount: 6
                    elide: Text.ElideRight
                }
            }
        }
    }

    NumberAnimation { id: fadeIn; target: card; property: "opacity"; to: 1; duration: 150 }
    SequentialAnimation {
        id: fadeOut
        NumberAnimation { target: card; property: "opacity"; to: 0; duration: 250 }
        ScriptAction { script: { win.visible = false; win.showNext() } }
    }
    Timer { id: hold; onTriggered: fadeOut.start() }
}
