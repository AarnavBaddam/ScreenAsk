# ScreenAsk

Press **⌥⇧Space** (Option + Shift + Space) in any app. ScreenAsk takes a screenshot and asks ChatGPT about it.
Or turn on **Watch** and it answers each question that appears on your screen, one at a time, top to bottom.

Works on any Mac with macOS 14 (Sonoma) or newer, Apple silicon or Intel.

## Download and install

1. **[Download ScreenAsk.dmg](https://github.com/AarnavBaddam/ScreenAsk/releases/latest/download/ScreenAsk.dmg)**
2. Open the downloaded file. A window appears with ScreenAsk and an Applications folder.
3. Drag **ScreenAsk** onto **Applications**.
4. Open your **Applications** folder and double-click **ScreenAsk**.

### "Apple could not verify ScreenAsk…" (first time only)

Your Mac shows this for apps from outside the App Store. To allow it once:

1. Click **Done** on the message.
2. Open **System Settings** (Apple menu  › System Settings) and click **Privacy & Security** in the sidebar.
3. Scroll down. Next to *"ScreenAsk" was blocked*, click **Open Anyway**.
4. Enter your Mac password if asked, then click **Open Anyway** again.

On macOS 14 (Sonoma) you can instead right-click ScreenAsk in Applications, choose **Open**, then click **Open**.

You only do this once. After that, ScreenAsk opens normally.

## Setup

ScreenAsk walks you through setup when it opens:

1. **Enter your name.** ScreenAsk is licensed: about once a day it sends your name, a random ID for this Mac and the app version
   to the developer's server to check your license. You can turn this off with **License Check** in the menu.
2. **Connect to ChatGPT.** Either paste an OpenAI API key (from [platform.openai.com/api-keys](https://platform.openai.com/api-keys), billed by OpenAI),
   or click **Use Codex Sign-In Instead** and sign in to ChatGPT in your browser. That needs the Codex command-line tool
   on this Mac (`npm i -g @openai/codex`).
3. **Allow screen access.** Click **Open System Settings**, turn on ScreenAsk, then click **Relaunch** in ScreenAsk.

## Using it

ScreenAsk lives in the menu bar (the eye icon at the top right of your screen).

- **Ask:** press ⌥⇧Space, type a question or just press Return.
- **Watch:** click the eye › **Start Watching**. The eye turns red. Answers pop up as notifications.
  Click the eye › **Stop Watching** to turn it off.
  Or tap the **right ⌘** key alone to turn Watch on and off. Turning it off clears ScreenAsk's notifications.
  This needs ScreenAsk turned on in System Settings › Privacy & Security › Accessibility (it asks the first time you
  start Watch); quit and reopen it after.
- **Settings:** click the eye › **Settings…** to change the prompt, what the notification says,
  where notifications appear on screen, and how long they stay.

## Build from source

```sh
./build.sh   # makes build/ScreenAsk.app and build/ScreenAsk.dmg
```

Needs the Xcode command line tools (`xcode-select --install`).
