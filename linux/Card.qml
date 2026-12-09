// The dark rounded panel every ScreenAsk window sits on. Controls inside take their colors from this palette.
import QtQuick

Rectangle {
    color: "#f01e1f24"
    radius: 16
    border.color: "#1fffffff"
    border.width: 1
    palette {
        window: "#1e1f24"
        windowText: "#f2f2f2"
        base: "#2a2b31"
        alternateBase: "#30313a"
        text: "#f2f2f2"
        button: "#34353d"
        buttonText: "#f2f2f2"
        brightText: "#ffffff"
        highlight: "#4c8dff"
        highlightedText: "#ffffff"
        placeholderText: "#8a8b92"
        light: "#4a4b53"
        midlight: "#3c3d45"
        mid: "#2e2f36"
        dark: "#17181c"
        shadow: "#000000"
        link: "#7fb0ff"
    }
}
