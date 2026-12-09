// Spotlight-style panel in the upper third of the focused monitor.
// It takes the keyboard while open and Hyprland hands it back to your window when it closes.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: panel
    property var app
    property string thumb: ""
    property bool busy: false
    property string lastAnswer: ""

    visible: false
    color: "transparent"
    anchors.top: true
    margins.top: screen ? Math.round(screen.height * 0.22) : 200
    exclusionMode: ExclusionMode.Ignore
    implicitWidth: 640
    implicitHeight: card.height
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "screenask-ask"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    function open(path) {
        turns.clear()
        busy = false
        lastAnswer = ""
        thumb = "file://" + path
        input.text = ""
        if (!visible) screen = app.focusedScreen()
        visible = true
        input.forceActiveFocus()
    }

    function close() {
        if (!visible) return
        visible = false
        turns.clear()
        app.send({ t: "askClose" })
    }

    function submit() {
        if (busy) return
        busy = true
        app.send({ t: "askSend", q: input.text })
        input.text = ""
    }

    function handle(m) {
        if (m.t === "askTurn") {
            turns.append({ question: m.question, answer: "", failure: "" })
            lastAnswer = ""
            return
        }
        const last = turns.count - 1
        if (last < 0) return
        if (m.t === "askDelta") {
            lastAnswer = m.text  // the backend sends the whole answer so far, already cleaned
            turns.setProperty(last, "answer", lastAnswer)
        } else if (m.t === "askDone") {
            lastAnswer = m.text
            turns.setProperty(last, "answer", m.text)
            busy = false
        } else if (m.t === "askError") {
            turns.setProperty(last, "failure", m.text)
            busy = false
        }
    }

    ListModel { id: turns }

    Card {
        id: card
        width: parent.width
        height: column.implicitHeight + 32

        ColumnLayout {
            id: column
            x: 16
            y: 16
            width: parent.width - 32
            spacing: 12

            RowLayout {
                spacing: 12
                Image {
                    source: panel.thumb
                    cache: false
                    sourceSize.height: 68
                    fillMode: Image.PreserveAspectFit
                    Layout.preferredHeight: 34
                    Layout.preferredWidth: 34 * implicitWidth / Math.max(1, implicitHeight)
                    ToolTip.visible: thumbHover.hovered
                    ToolTip.text: "This screenshot is sent with your first question"
                    HoverHandler { id: thumbHover }
                }
                TextField {
                    id: input
                    Layout.fillWidth: true
                    font.pixelSize: 18
                    background: null
                    placeholderText: turns.count ? "Ask a follow-up" : "Ask about your screen, or press Return"
                    onAccepted: panel.submit()
                    Keys.onEscapePressed: panel.close()
                }
                BusyIndicator {
                    running: panel.busy
                    visible: panel.busy
                    Layout.preferredWidth: 22
                    Layout.preferredHeight: 22
                }
                ToolButton { text: "✕"; onClicked: panel.close() }
            }

            Rectangle {
                visible: turns.count > 0
                Layout.fillWidth: true
                implicitHeight: 1
                color: "#26ffffff"
            }

            Flickable {
                id: flick
                visible: turns.count > 0
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(440, Math.max(60, answers.implicitHeight))
                contentHeight: answers.implicitHeight
                clip: true
                onContentHeightChanged: contentY = Math.max(0, contentHeight - height)  // follow the answer as it streams
                ScrollBar.vertical: ScrollBar {}

                Column {
                    id: answers
                    width: flick.width
                    spacing: 16
                    Repeater {
                        model: turns
                        Column {
                            required property string question
                            required property string answer
                            required property string failure
                            width: answers.width
                            spacing: 6
                            Label { width: parent.width; text: question; font.bold: true; color: "#a0a1a8"; wrapMode: Text.Wrap }
                            Label { visible: failure !== ""; width: parent.width; text: "⚠ " + failure; color: "#ff6b6b"; wrapMode: Text.Wrap }
                            Label { visible: failure === "" && answer === ""; text: "Looking at your screen…"; color: "#a0a1a8" }
                            TextEdit {
                                visible: failure === "" && answer !== ""
                                width: parent.width
                                text: answer
                                textFormat: TextEdit.MarkdownText
                                readOnly: true
                                selectByMouse: true
                                wrapMode: TextEdit.Wrap
                                font.pixelSize: 14
                                color: "#f2f2f2"
                                selectionColor: "#4c8dff"
                                // Answers can echo text from the screen: open only web links.
                                onLinkActivated: link => { if (/^https?:\/\//i.test(link)) Qt.openUrlExternally(link) }
                            }
                        }
                    }
                }
            }

            RowLayout {
                visible: turns.count > 0
                Label { Layout.fillWidth: true; text: "Return to send · Esc to close"; color: "#70717a"; font.pixelSize: 11 }
                Button {
                    text: "Copy Answer"
                    enabled: panel.lastAnswer !== ""
                    onClicked: Quickshell.clipboardText = panel.lastAnswer
                }
            }
        }
    }
}
