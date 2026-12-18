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

    // Tiny square badge: just the answer letter(s) and the guess mark, nothing else.
    Card {
        id: card
        readonly property int pad: 5
        width: Math.max(26, label.implicitWidth + pad * 2)
        height: Math.max(26, label.implicitHeight + pad * 2)
        radius: 7
        opacity: 0
        color: "#000000"  // solid card; the 50% opacity below keeps it discreet

        Label {
            id: label
            anchors.centerIn: parent
            width: Math.min(implicitWidth, 200)
            text: win.message
            textFormat: Text.PlainText  // never interpret AI/screen text as markup
            color: "#ffffff"
            horizontalAlignment: Text.AlignHCenter
            font.bold: true
            font.pixelSize: 13
            wrapMode: Text.Wrap
            maximumLineCount: 3
            elide: Text.ElideRight
        }
    }

    NumberAnimation { id: fadeIn; target: card; property: "opacity"; to: 0.5; duration: 150 }
    SequentialAnimation {
        id: fadeOut
        NumberAnimation { target: card; property: "opacity"; to: 0; duration: 250 }
        ScriptAction { script: { win.visible = false; win.showNext() } }
    }
    Timer { id: hold; onTriggered: fadeOut.start() }
}
