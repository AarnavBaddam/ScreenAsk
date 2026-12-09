// Settings: the standing prompt, what the notification says, where popups appear and how long they stay.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: win
    property var app
    property var toast
    readonly property string defaultPrompt: "Help with whatever is on my screen. Be brief."
    readonly property bool system: position.currentValue === "system"

    visible: false
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    implicitWidth: 480
    implicitHeight: card.height
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "screenask-settings"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    function open(s) {
        prompt.text = s.prompt
        notify.text = s.notifyInstruction
        position.currentIndex = Math.max(0, position.indexOfValue(s.toastPosition))
        seconds.value = Math.round(s.toastSeconds * 2)
        if (!visible) screen = app.focusedScreen()
        visible = true
        card.forceActiveFocus()
    }

    function save() {
        app.send({ t: "saveSettings", settings: {
            prompt: prompt.text, notifyInstruction: notify.text,
            toastPosition: position.currentValue, toastSeconds: seconds.value / 2 } })
        visible = false
    }

    component Field: ColumnLayout {
        property string title
        property string hint
        property alias text: area.text
        property int boxHeight: 80
        Layout.fillWidth: true
        spacing: 6
        Label { text: title; font.bold: true; font.pixelSize: 14 }
        Label { Layout.fillWidth: true; text: hint; color: "#a0a1a8"; font.pixelSize: 11; wrapMode: Text.Wrap }
        ScrollView {
            Layout.fillWidth: true
            Layout.preferredHeight: boxHeight
            TextArea { id: area; wrapMode: TextArea.Wrap; font.pixelSize: 13 }
        }
    }

    Card {
        id: card
        width: parent.width
        height: column.implicitHeight + 44
        focus: true
        Keys.onEscapePressed: win.visible = false

        ColumnLayout {
            id: column
            x: 22
            y: 22
            width: parent.width - 44
            spacing: 18

            Label { text: "Settings"; font.pixelSize: 22; font.bold: true }

            Field {
                id: prompt
                title: "Standing prompt"
                hint: "Sent to ChatGPT with every screenshot while watching."
                boxHeight: 90
            }
            Field {
                id: notify
                title: "Notification"
                hint: "What ChatGPT should write in the notification each time a response is done. Leave empty to get the answer itself."
                boxHeight: 70
            }

            ColumnLayout {
                spacing: 8
                Layout.fillWidth: true
                Label { text: "Where notifications appear"; font.bold: true; font.pixelSize: 14 }
                RowLayout {
                    ComboBox {
                        id: position
                        textRole: "text"
                        valueRole: "value"
                        implicitContentWidthPolicy: ComboBox.WidestText
                        model: [
                            { value: "topLeft", text: "Top Left" }, { value: "top", text: "Top Center" },
                            { value: "topRight", text: "Top Right" }, { value: "left", text: "Left" },
                            { value: "center", text: "Center" }, { value: "right", text: "Right" },
                            { value: "bottomLeft", text: "Bottom Left" }, { value: "bottom", text: "Bottom Center" },
                            { value: "bottomRight", text: "Bottom Right" }, { value: "system", text: "Desktop notifications" }
                        ]
                    }
                    Button {
                        text: "Preview"
                        enabled: !win.system
                        onClicked: win.toast.show({ text: "This is where answers will appear.",
                                                    position: position.currentValue, seconds: seconds.value / 2 })
                    }
                }
                RowLayout {
                    enabled: !win.system
                    Label { text: "Stays on screen for" }
                    SpinBox {
                        id: seconds
                        from: 2
                        to: 30  // half seconds: 1 to 15 seconds
                        editable: true
                        textFromValue: v => (v / 2).toFixed(1)
                        valueFromText: t => Math.round(parseFloat(t) * 2)
                    }
                    Label { text: "seconds" }
                }
                Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    font.pixelSize: 11
                    color: "#a0a1a8"
                    text: win.system ? "Uses your desktop's notifications, shown and kept by your shell's notification center."
                                     : "Shown on the monitor you're using. Clicks pass through it."
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Button { text: "Reset Prompt"; onClicked: prompt.text = win.defaultPrompt }
                Item { Layout.fillWidth: true }
                Button { text: "Cancel"; onClicked: win.visible = false }
                Button { text: "Save"; highlighted: true; onClicked: win.save() }
            }
        }
    }
}
