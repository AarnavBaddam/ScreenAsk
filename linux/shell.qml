// ScreenAsk for Hyprland. Start it with: qs -c screenask
// This file draws the windows; screenask.py (started below) does the screenshots, ChatGPT, Watch and the tray icon.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

ShellRoot {
    id: root
    property bool quitting: false

    function send(msg) {
        backend.write(JSON.stringify(msg) + "\n")
    }

    // The monitor with keyboard focus: in Hyprland, by default, the one under the mouse.
    function focusedScreen() {
        const name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
        const screens = Quickshell.screens
        for (let i = 0; i < screens.length; i++)
            if (screens[i].name === name)
                return screens[i]
        return screens[0]
    }

    function handle(m) {
        switch (m.t) {
        case "toast": popups.enqueue(m.text, m.position, m.seconds); break
        case "clearToasts": popups.clear(); break
        case "askOpen": askPanel.open(m.thumb); break
        case "askTurn": case "askDelta": case "askDone": case "askError": askPanel.handle(m); break
        case "settings": settingsPanel.open(m.settings); break
        case "setup": setupPanel.open(m); break
        case "keys": setupPanel.updateKeys(m); break
        case "quit": root.quitting = true; Qt.quit(); break
        }
    }

    Process {
        id: backend
        command: ["python3", Quickshell.shellDir + "/screenask.py"]
        running: true
        stdinEnabled: true
        stdout: SplitParser {
            onRead: data => {
                let msg
                try { msg = JSON.parse(data) } catch (e) { console.warn("screenask:", data); return }
                root.handle(msg)
            }
        }
        stderr: SplitParser { onRead: data => console.warn(data) }
        onRunningChanged: if (!running && !root.quitting) restart.start()
    }

    Timer { id: restart; interval: 2000; onTriggered: backend.running = true }  // the backend crashed: start it again

    // Hotkeys and the desktop entry call these: qs -c screenask ipc call screenask <name>
    IpcHandler {
        target: "screenask"
        function ask(): void { if (askPanel.visible) askPanel.close(); else root.send({ t: "ask" }) }  // the hotkey toggles
        function toggleWatch(): void { root.send({ t: "toggleWatch" }) }
        function settings(): void { root.send({ t: "openSettings" }) }
        function setup(): void { root.send({ t: "openSetup" }) }
        function quit(): void { root.send({ t: "quit" }) }
    }

    Toast { id: popups; app: root }
    AskPanel { id: askPanel; app: root }
    SettingsPanel { id: settingsPanel; app: root; toast: popups }
    SetupPanel { id: setupPanel; app: root }
}
