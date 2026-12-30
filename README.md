<div align="center">
  <img src="Docs/Brand/skydive.webp" width="100%" alt="Skydive for iOS: control your iPhone by voice or text">
  <br><br>
  <strong>Talk or type. Your iPhone does the rest.</strong>
  <br><br>
  <a href="LICENSE"><img src="https://img.shields.io/badge/code-Apache--2.0-blue" alt="Code license: Apache 2.0"></a>
  <img src="https://img.shields.io/badge/iOS-27-black?logo=apple" alt="iOS 27">
  <img src="https://img.shields.io/badge/Swift-6-orange?logo=swift&logoColor=white" alt="Swift 6">
  <a href="https://github.com/cheikhbayeba7/skydive-ios/stargazers"><img src="https://img.shields.io/github/stars/cheikhbayeba7/skydive-ios" alt="GitHub stars"></a>
  <br><br>
  <a href="README.fr.md">🇫🇷 Français</a> &nbsp; · &nbsp;
  <a href="https://github.com/cheikhbayeba7/skydive-ios/releases">Download</a> &nbsp; · &nbsp;
  <a href="#build-for-iphone">Build</a> &nbsp; · &nbsp;
  <a href="#first-session">First session</a> &nbsp; · &nbsp;
  <a href="#what-this-version-adds">Features</a> &nbsp; · &nbsp;
  <a href="#privacy-and-control">Privacy</a> &nbsp; · &nbsp;
  <a href="#faq">FAQ</a>
</div>

<br>

> **“Open Spotify and go to Your Library.”**<br>
> **“Write a note with tomorrow’s shopping list.”**<br>
> **“Text myself: call the bank at 9.”** You tap **Confirm** before it’s sent.

Skydive sees your iPhone’s screen, then taps, swipes and types across your apps to do what you ask. Once the app is installed and paired, you no longer need the Mac.

This version builds on [JuanQuenga/skydive-ios](https://github.com/JuanQuenga/skydive-ios). It **works with a free Apple account**, remembers past sessions and asks before sending messages.

> [!NOTE]
> **Unofficial and experimental.** This project isn’t affiliated with OpenAI or Apple. You need a ChatGPT account with Skydive access, and OpenAI can change the service at any time. Check [OpenAI’s Skydive page](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) for current plans and regions.

## What this version adds

| | |
|---|---|
| **Free Apple account** | Uses the WireGuard app instead of a VPN extension that needs a paid developer account. [How it works](Docs/wireguard.md) (in French) |
| **Type or talk** | Send written requests during a session and mute the microphone when you can’t speak. |
| **Memory** | Remembers past sessions for 30 days. Saved on the iPhone, separate for each ChatGPT account, and erasable at any time. |
| **Knows your phone** | Knows which apps are installed and follows your personal instructions. You can turn off app name sharing. |
| **Your approval before sending** | **Confirm** and **Cancel** appear in the Dynamic Island. With no answer, nothing is confirmed. |
| **Any text** | Types accents, emoji, other scripts and long text. |
| **Quota at a glance** | Shows how much Skydive time you have left. |
| **French interface** | Follows the iPhone’s language. |

## See what you have left

<img src="Docs/Brand/usage-en.webp" width="300" align="right" alt="Usage screen with sample data: 75% of the Skydive trial left, about 45 of 60 minutes">

Open **Settings → Usage & history**. Bars start at 100% and go down to 0%, like OpenAI’s own. They turn orange at 25% and red at 10%.

- **Plus trial:** percentage left, plus an estimate of minutes left and used out of 60.
- **Plans with a shared quota, such as Pro:** percentage only. OpenAI doesn’t report minutes for these plans, so the app doesn’t make them up.
- **ChatGPT and Codex:** shown separately when their quota differs from Skydive’s.

The screenshot uses sample data. The Pro display is based on OpenAI’s documentation and hasn’t been checked with a real Pro account.

<br clear="right">

## Install the IPA

Download the unsigned app from [Releases](https://github.com/cheikhbayeba7/skydive-ios/releases), then sign it with your own Apple account. A free account works. Follow the [installation guide](Docs/install-ipa.md).

## Build for iPhone

Use a **physical iPhone running iOS 27** with Developer Mode enabled. On the Mac, select Xcode 27, prepare the phone in Xcode, and use any Apple development team. A free account works, but its signature expires after seven days.

Install Git, Python 3, XcodeGen, ripgrep and Rust via rustup. Ensure both `cargo` and `rustup` are on your path.

```sh
git clone https://github.com/cheikhbayeba7/skydive-ios.git
cd skydive-ios
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Set your unique bundle ID and team ID in the ignored local configuration.

```xcconfig
PROBE_BUNDLE_ID = com.example.skydive
PROBE_TEAM = YOUR_TEAM_ID
```

```sh
bash Scripts/build-macos.sh
open CellUseDemo.xcodeproj
```

The [build script](Scripts/build-macos.sh) fetches the pinned dependencies, builds the Rust bridge, generates the Xcode project, compiles an unsigned device build, and runs the Swift package tests. Select the **CellUseDemo** scheme and your iPhone in Xcode. Choose **Product → Run** to sign and install **Skydive**.

## First session

| | On your iPhone |
|:--:|:--|
| **01** | **Connect ChatGPT.** Approve sign-in on OpenAI’s page. The app saves your session in the iPhone Keychain. |
| **02** | **Set up phone control.** Keep Wi-Fi on and your phone upright. Allow Local Network access and turn on the Skydive tunnel in [WireGuard](Docs/wireguard.md). If prompted, follow the pairing instructions below. |
| **03** | **Start session.** Confirm sharing and allow the microphone. Wait for **Listening**, then say *“Open Calculator and tap seven.”* |
| **04** | **Check the result.** Tap the Live Activity to return to Skydive. Choose **Pause** to take a break or **Stop session** to finish. |

<details>
<summary><strong>Pair this iPhone for the first time</strong></summary>

In **Settings → Phone control**, tap **Start pairing**. Wait for six digits to appear before leaving Skydive. Open the iPhone’s **Settings → Privacy & Security → Developer Mode**, select **Skydive**, and enter the code. Keep it private.

Return to Skydive and tap **Done** when the screen and touch checks finish. Future sessions reuse the saved pairing.

</details>

<details>
<summary><strong>Using Tailscale or another VPN?</strong></summary>

The Skydive tunnel in the [WireGuard app](Docs/wireguard.md) routes phone-control traffic back to the iPhone. Turning it on disconnects another VPN, including Tailscale. Stopping voice control leaves the tunnel on for the next session.

To turn it off, open WireGuard and switch off the Skydive tunnel. Reconnect your usual VPN if needed.

</details>

## Opening apps

Try “Open Spotify”, “Open Clock” or “Open Apple Maps”. Skydive keeps one app-service connection per paired session and handles launches alongside screenshot capture. It doesn’t terminate running apps or pass arguments. If the app service is unavailable, Skydive can still use Home or Search. Check the destination since a successful request doesn’t guarantee the app came to the front.

Use **Settings → Open apps directly** to turn this feature on or off. **Usage & history** separates time waiting for a launch request to be picked up, time spent in the app service and time waiting for the next screen.

For a fixed alarm routine, create a shortcut called **Skydive Alarms** in Apple Shortcuts. Choose your usual alarms and set the action to **Turn On** so running it twice doesn’t turn them off. Test it, then enable **Settings → Use my alarm shortcut**. Say “Run my alarm shortcut” from the listening screen. Only enable this if you trust the shortcut, since it can run all its actions. Skydive sends no parameters and allows one attempt per session. Requests for specific time ranges still use visual control in Clock.

## Privacy and control

> [!IMPORTANT]
> **Start session** shares your microphone and entire screen, including visible notifications. After the first confirmation, sharing starts with one tap. Returning to the app keeps sharing active until you pause or stop.

- **Your controls** · Use **Settings → Ask before sharing next time** to restore the confirmation. Sign out in Settings to remove the saved ChatGPT session.
- **Your data** · The local report records timings, command categories and outcomes. It excludes screenshots, audio, transcripts, typed text and coordinates. Session memory is stored separately and can contain what you asked and what appeared on screen. Skydive keeps the latest 20 reports on this iPhone, including start dates and build numbers. Use **Settings → Usage & history → Delete history** to clear them.
- **Your usage** · **Settings → Usage & history** shows the Skydive quota left and estimates what each session used. Rounding, delayed updates and other activity can affect the estimate.
- **Your approval** · The assistant decides when to ask for approval. If it doesn’t ask, the app can’t recognize a Send button by itself. Start with messages that don’t matter.
- **Your memory** · Memory and app names are sent to OpenAI during a session unless you turn them off in **Settings → Memory & preferences**.
- **Your safety** · A delivered tap can still hit the wrong target. Supervise actions, silence sensitive notifications and pause before opening private screens. Avoid purchases, passwords and destructive actions.

### Starting with the Action Button

On supported iPhones, open **Settings → Action Button → Shortcut → Choose a Shortcut** and select **Start Skydive**. Press and hold the button to launch the app. The shortcut requires local authentication and follows the same sign-in, setup and sharing preferences as the Start button. It leaves an active or paused session alone.

### Reading feedback and reviewing a run

The compact Dynamic Island shows five microphone bars while listening, and switches to a short preview when Skydive replies. The app checks the latest sound levels every 40 ms while backgrounded and skips redundant updates. The flower turns as Skydive performs actions or changes state. iOS controls how often the display refreshes. Press and hold to read the full preview. Skydive asks iOS to expand the Island only for answers, explicit spoken replies, and issues or questions for you—routine UI actions stay quiet. Progress updates stay quiet. iOS controls expansion and may play a sound. If screen updates or touch control stall, press and hold the Island for recovery instructions.

Choose **Settings → Hide reply previews** to keep reply text in Skydive. If Live Activities are unavailable, you can still read answers in the app.

Tap the **speech bubbles** at the top left to read, copy or share a reply. The latest 30 replies are stored in a protected file on this iPhone, excluded from backups and separate from run reports. Swipe to delete one, use the trash button to clear all, or sign out to erase history. Opening replies keeps the current session sharing. Pause first to keep past answers off the shared screen.

Open **Settings → Usage & history** and choose a run. The timeline shows when a command arrived for processing, how long it spent waiting in the queue, and how long the app waited for a new screen after delivery. The scroll categories describe finger travel as a fraction of the screen (8%, 25%, or 64%). Actual list movement depends on the app. The timeline keeps the latest 512 events per run. Help and reply events record their category only.

### Screen capture and microphone

Skydive streams a sequence of screenshots over WebRTC. It skips duplicate frames, waits for fresh images after taps and checks whether a list is still moving after a scroll. Fast animations can still make the next action take longer.

Use **Settings → Test microphone** to check sound locally without starting a session. **Test phone control** checks screenshot capture over the local VPN. Neither test sends audio or screenshots to OpenAI.

<details>
<summary><strong>Why we left out HEVC capture and Automation Mode</strong></summary>

- **HEVC display streaming.** During testing, both Skydive and Voice Memos received silence, even after Skydive closed. Restarting the iPhone restored sound. An [Apple engineer explains](https://developer.apple.com/forums/thread/837948) that interactive Device Hub sessions disable microphone and camera input for privacy. That makes the display service a likely cause. We couldn't confirm why the silence persisted or isolate the codec itself.
- **Automation Mode.** We tried reading the accessibility state of switches before tapping them. iOS sometimes requested a passcode on every session, startup could stall, and the automation indicator sometimes remained after Stop. This build uses screenshots to locate controls. Check important results, especially alarms.

</details>

## Inside the app

| Layer | What it does |
|---|---|
| [SwiftUI](Examples/CellUseDemo/GlideHome.swift) · [Metal](Examples/CellUseDemo/SkydiveGlass.swift) | Renders the glass mark and manages session controls. The animation respects Reduce Motion. |
| [WebRTC](Examples/CellUseDemo/GlideLive.swift) | Carries microphone audio, screen frames, commands and acknowledgments directly between the phone and Skydive. |
| [Frame processing](Examples/CellUseDemo/SkydiveRenderer.swift) | Resizes screen images off the main thread and skips identical frames when the screen is idle. |
| [Touch delivery](Examples/CellUseDemo/GlideCommands.swift) | Maintains contact through a drag and rejects queued input from an earlier screen after navigation. |
| [Live Activity](Examples/SkydiveActivity/SkydiveWidget.swift) | Shows sharing status on the Lock Screen and short replies in the expanded Dynamic Island. |
| [Local diagnostics](Examples/CellUseDemo/GlideDiagnostics.swift) | Records the last run and separates screen processing time from command execution. |

<details>
<summary><strong>Run the app checks on macOS</strong></summary>

```sh
set -e
for check in audio live reconnect login diagnostics renderer glass memory approval; do
  bash "Scripts/test-${check}.sh"
done
```

The glass test needs a Metal-capable Mac. These checks cover local behavior. Voice recognition, account access and accurate placement on the Home Screen still require a physical-device test.

</details>

## FAQ

**Do I need a Mac?** To build the app, yes. With the IPA, you only need a signing tool, but preparing the iPhone was only tested with a Mac and Xcode. You don’t need a computer to use the app afterwards.

**Does a free Apple account work?** Yes. Apple’s free signature expires after seven days, so you need to reinstall the app each week.

**Which iPhone do I need?** One running iOS 27. This version was tested on an iPhone 14 Pro.

**Can I use another VPN at the same time?** No. iOS keeps one VPN active, and Skydive needs its own WireGuard tunnel to control the phone.

**Can it buy things or enter passwords?** Its instructions forbid it, but an AI can make mistakes. Watch what it does and stop the session if needed.

**Is there a ready-to-install app?** There’s an [unsigned IPA](Docs/install-ipa.md) that you sign yourself. It isn’t on the App Store.

## Contributing

Bug fixes, translations and tests on other iPhones and plans are welcome. [Open an issue](https://github.com/cheikhbayeba7/skydive-ios/issues/new/choose) for a bug, an idea or a question, or send a pull request. Read [CONTRIBUTING.md](CONTRIBUTING.md) first, and never share pairing files, signing files or private screenshots.

If Skydive is useful to you, a ⭐ helps other people find it.

## Future features

**Optional spoken replies** · Skydive could use Grok text-to-speech to read replies aloud while you’re using another app. Only the reply text would go to Grok. Skydive would keep handling microphone input and phone control, and you could still read each reply in your inbox.

## Credits

Based on [Skydive for iOS](https://github.com/JuanQuenga/skydive-ios) by Juan Quenga. Also built on [cell-use](https://github.com/Raynan00/cell-use/tree/61871a1df2ffe9850c13b599318b6c4e4292daee), [DeviceHub](https://github.com/JaviSoto/device-hub-ios), [idevice](https://github.com/jkcoxson/idevice) and [WebRTC](https://github.com/stasel/WebRTC). The live connection follows [Freefall’s protocol notes](https://github.com/colonelpanic8/freefall/blob/main/docs/protocol.md), and session memory also draws on [Ripcord](https://github.com/INotSleep/ripcord).

The Skydive artwork comes from the ChatGPT Mac app. This project is independent of OpenAI. See [LICENSE](LICENSE), [NOTICE](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md) for attribution.
