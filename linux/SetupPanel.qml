// Setup, in three steps: welcome, connect ChatGPT (API keys or the Codex sign-in), then the hotkeys.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: win
    property var app
    property int step: 0
    property bool checking: false
    property var info: ({ keys: [], active: -1, useCodex: false, problem: null, missing: [], config: "", lines: "", bound: false })
    readonly property var packages: ({ grim: "grim", hyprctl: "hyprland", qs: "quickshell" })

    visible: false
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    implicitWidth: 560
    implicitHeight: 580
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "screenask-setup"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    function open(m) {
        info = m
        step = m.step
        checking = false
        keyField.text = ""
        if (!visible) screen = app.focusedScreen()
        visible = true
        card.forceActiveFocus()
    }

    function updateKeys(m) {
        info = Object.assign({}, info, m)
        checking = false
        if (m.added) keyField.text = ""
    }

    function addKey() {
        if (!keyField.text.trim() || checking) return
        checking = true
        info = Object.assign({}, info, { problem: null })
        app.send({ t: "addKey", key: keyField.text })
    }

    function useCodex(on) {
        app.send({ t: "setCodex", on: on })
        info = Object.assign({}, info, { useCodex: on, problem: null })
        step = 2
    }

    function finish(tryNow) {
        app.send({ t: "finishSetup", tryNow: tryNow })
        visible = false
    }

    component Title: Label { font.pixelSize: 26; font.bold: true }
    component Body: Label { Layout.fillWidth: true; wrapMode: Text.Wrap; color: "#b8b9c0"; font.pixelSize: 13 }
    component Small: Label { Layout.fillWidth: true; wrapMode: Text.Wrap; color: "#80818a"; font.pixelSize: 11 }
    component Keycap: Label {
        font.pixelSize: 20
        padding: 10
        leftPadding: 16
        rightPadding: 16
        background: Rectangle { radius: 10; color: "#34353d" }
    }

    Card {
        id: card
        anchors.fill: parent
        focus: true
        Keys.onEscapePressed: win.visible = false

        Row {
            id: dots
            anchors.horizontalCenter: parent.horizontalCenter
            y: 30
            spacing: 8
            Repeater {
                model: 3
                Rectangle {
                    required property int index
                    width: index === win.step ? 22 : 8
                    height: 8
                    radius: 4
                    color: index <= win.step ? "#4c8dff" : "#40ffffff"
                    Behavior on width { NumberAnimation { duration: 150 } }
                }
            }
        }

        StackLayout {
            anchors { fill: parent; topMargin: 60; leftMargin: 40; rightMargin: 40; bottomMargin: 30 }
            currentIndex: win.step

            // Welcome
            ColumnLayout {
                spacing: 14
                Item { Layout.fillHeight: true }
                Image {
                    Layout.alignment: Qt.AlignHCenter
                    source: Qt.resolvedUrl("icon.svg")
                    sourceSize: Qt.size(96, 96)
                }
                Title { Layout.alignment: Qt.AlignHCenter; text: "Welcome to ScreenAsk" }
                Body {
                    horizontalAlignment: Text.AlignHCenter
                    text: "Press <b>Alt+Shift+Space</b> in any app. ScreenAsk takes a screenshot and asks ChatGPT about it."
                }
                Small { horizontalAlignment: Text.AlignHCenter; text: "Setup takes about a minute: connect ChatGPT, then add the hotkeys." }
                Label {
                    Layout.fillWidth: true
                    visible: win.info.missing.length > 0
                    wrapMode: Text.Wrap
                    color: "#ffb454"
                    horizontalAlignment: Text.AlignHCenter
                    text: "Missing: " + win.info.missing.join(", ") + ". Install with: sudo pacman -S "
                          + win.info.missing.map(t => win.packages[t] || t).join(" ")
                }
                Item { Layout.fillHeight: true }
                Button {
                    Layout.alignment: Qt.AlignHCenter
                    text: "Get Started"
                    highlighted: true
                    onClicked: win.step = (win.info.keys.length || win.info.useCodex) ? 2 : 1
                }
            }

            // Connect ChatGPT
            ColumnLayout {
                spacing: 10
                Item { Layout.fillHeight: true }
                Title { text: "Connect OpenAI" }
                Body { text: "ScreenAsk sends your questions to OpenAI's API. The API is billed separately: pay as you go, and ChatGPT Plus doesn't include it." }
                Button {
                    flat: true
                    text: "1. Create an API key at platform.openai.com ↗"
                    onClicked: Qt.openUrlExternally("https://platform.openai.com/api-keys")
                }
                Body { text: "2. Copy it, then paste it below with Ctrl+V." }
                Repeater {
                    model: win.info.keys
                    RowLayout {
                        required property string modelData
                        required property int index
                        Layout.fillWidth: true
                        Label { text: "🔑 " + modelData; font.family: "monospace" }
                        Label { visible: index === win.info.active; text: "In use"; color: "#5fd068"; font.pixelSize: 11 }
                        Item { Layout.fillWidth: true }
                        ToolButton { text: "−"; onClicked: win.app.send({ t: "removeKey", index: index }) }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    TextField {
                        id: keyField
                        Layout.fillWidth: true
                        echoMode: TextInput.Password
                        placeholderText: win.info.keys.length ? "Add another key (optional)" : "sk-…"
                        onAccepted: win.addKey()
                    }
                    Button { text: "Add"; enabled: keyField.text !== "" && !win.checking; onClicked: win.addKey() }
                    BusyIndicator { running: win.checking; visible: win.checking; Layout.preferredWidth: 22; Layout.preferredHeight: 22 }
                }
                Label { Layout.fillWidth: true; visible: !!win.info.problem; text: "⚠ " + win.info.problem; color: "#ff6b6b"; wrapMode: Text.Wrap }
                Small { text: "With more than one key, ScreenAsk switches to the next one by itself when a key hits its limit. Keys are saved in ~/.config/screenask/keys.json, readable only by you, and sent only to OpenAI." }
                Item { Layout.fillHeight: true }
                RowLayout {
                    Button { text: "Back"; onClicked: win.step = 0 }
                    Item { Layout.fillWidth: true }
                    Button {
                        text: "Use Codex Sign-In Instead"
                        onClicked: win.useCodex(true)
                        ToolTip.visible: hovered
                        ToolTip.text: "Answers go through the Codex CLI's ChatGPT sign-in (codex-p). No API key or billing needed."
                    }
                    Button {
                        text: "Continue"
                        highlighted: true
                        enabled: win.info.keys.length > 0 && !win.checking
                        onClicked: win.useCodex(false)
                    }
                }
            }

            // Hotkeys
            ColumnLayout {
                spacing: 12
                Item { Layout.fillHeight: true }
                Title { Layout.alignment: Qt.AlignHCenter; text: "You're All Set" }
                Row {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 8
                    Keycap { text: "Alt" }
                    Keycap { text: "Shift" }
                    Keycap { text: "Space" }
                }
                Body {
                    horizontalAlignment: Text.AlignHCenter
                    text: "Press it in any app, type a question, and press Return. Press Return with no question to get a description of your screen."
                }
                Body {
                    horizontalAlignment: Text.AlignHCenter
                    text: "Tap <b>right Super</b> to turn Watch on or off. ScreenAsk then answers each question that appears on your screen."
                }
                Label {
                    Layout.fillWidth: true
                    visible: win.info.bound
                    horizontalAlignment: Text.AlignHCenter
                    color: "#5fd068"
                    text: "✓ The hotkeys are in your Hyprland config."
                }
                Small { visible: !win.info.bound; text: "Add these lines to " + win.info.config + " and save. Hyprland applies them right away." }
                ScrollView {
                    visible: !win.info.bound
                    Layout.fillWidth: true
                    Layout.preferredHeight: 92
                    TextArea {
                        readOnly: true
                        selectByMouse: true
                        text: win.info.lines
                        font.family: "monospace"
                        font.pixelSize: 11
                        wrapMode: TextArea.WrapAnywhere
                    }
                }
                Button {
                    visible: !win.info.bound
                    text: "Copy Lines"
                    onClicked: Quickshell.clipboardText = win.info.lines
                }
                Item { Layout.fillHeight: true }
                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    Button { text: "Done"; onClicked: win.finish(false) }
                    Button { text: "Try It Now"; highlighted: true; onClicked: win.finish(true) }
                }
            }
        }
    }
}
