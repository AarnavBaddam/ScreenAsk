# ScreenAsk for Arch Linux (Hyprland)

The same app as the Mac version, for Arch Linux on Hyprland. Built for the Serpantinum shell, but it works with any Quickshell or tray-capable bar.

- **Ask:** press **Alt+Shift+Space**, type a question or just press Return.
- **Watch:** tap **right Super** on its own. ScreenAsk answers each question that appears on your screen, one at a time, top to bottom.
  The tray eye turns red. Tap right Super again to stop. Stopping is silent and clears ScreenAsk's popups.
- **Tray:** click the eye in your bar's tray for Ask, Watch, Settings, API Keys, the Codex sign-in, Setup and Quit.
- **Quick ask:** double-tap **Alt**. `quickask.py` screenshots the focused monitor, asks Claude (then Codex, then
  Gemini through `agy` if those fail), and flashes the short answer for one second. An answer ending in `?`, like `B?`, is a guess. Bind it in Hyprland on Alt release, for example
  `hl.bind("ALT + Alt_L", hl.dsp.exec_cmd("/path/to/linux/quickask.py"), { release = true })`.
  Each AI gets 45 seconds; one that fails is skipped for 10 minutes. Claude and Codex can't read your files or browse
  the web. Gemini can, even sandboxed, so text on screen could steer it; it only runs when the other two fail.
  Recent answers are logged to `$XDG_RUNTIME_DIR/screenask-quick.log`.

## Install

```sh
git clone -b arch-linux https://github.com/AarnavBaddam/ScreenAsk.git
cd ScreenAsk
./linux/install.sh
```

The script installs what's missing (`python-gobject`, `python-pillow`, `grim`, and `quickshell` if you don't have it), copies ScreenAsk to `~/.config/quickshell/screenask`, adds it to your app launcher, and starts it.
Run it again to update.

Setup opens on first start. It connects ChatGPT (an OpenAI API key, or the Codex CLI's ChatGPT sign-in), then shows the lines to add to your Hyprland config.
For the Lua config (`~/.config/hypr/hyprland.lua`) they are:

```lua
hl.bind("ALT + SHIFT + space", hl.dsp.exec_cmd("qs -c screenask ipc call screenask ask"))
hl.bind("Super_R", hl.dsp.exec_cmd("qs -c screenask ipc call screenask toggleWatch"), { release = true })
hl.layer_rule({ match = { namespace = "^screenask" }, no_anim = true })
hl.on("hyprland.start", function() hl.exec_cmd("qs -c screenask") end)
```

For the older `hyprland.conf` format:

```
bind = ALT SHIFT, space, exec, qs -c screenask ipc call screenask ask
bindr = SUPER, Super_R, exec, qs -c screenask ipc call screenask toggleWatch
layerrule = noanim, ^(screenask)
exec-once = qs -c screenask
```

The `release` bind fires only when right Super is tapped alone, so Super shortcuts keep working.
The layer rule turns off Hyprland's slide-in for ScreenAsk's popups, so Watch can paint them out of its screenshots exactly.

## How it works

- `shell.qml` and the other `.qml` files are a small Quickshell config that draws the popups, the ask panel, Settings and Setup.
- `screenask.py` is started by it and does the rest: screenshots of the focused monitor with `grim`, ChatGPT, Watch, settings, keys and the tray icon.
  They talk in JSON lines over the script's stdin and stdout.
- Settings are in `~/.config/screenask/settings.json`. API keys are in `~/.config/screenask/keys.json`, readable only by you.
- Choose **Desktop notifications** in Settings to use your shell's notification center instead of ScreenAsk's own popups.

Check the backend without a desktop: `python3 linux/screenask.py --selftest`.
Logs: run `qs -c screenask` in a terminal.
