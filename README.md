# KARNA — Live Captions

High-contrast, zero-cost, real-time live captioning Android app for phone calls, browser-linked calls, and face-to-face conversations.

## Features

- **Call Link Mode (Two-Way Browser Relay):** Generate a 1-tap shareable link and send it to the caller via WhatsApp, SMS, or any app using the native Android share sheet. The caller opens the link in their browser (**no app install needed**), speaks, and their words appear live on your screen. Reply by typing or speaking — your reply is read aloud to the caller in their browser via Web Speech synthesis.
- **Mic / Face-to-Face Mode:** Real-time live captions directly from the Android microphone using native speech recognition (`speech_to_text`) with offline-first language pack support and automatic online fallback when an offline pack is missing.
- **6 Indian Languages (One-Tap Mid-Call Switching):** Switch spoken recognition language at any time — in Call Link mode, the language change is pushed live to the caller's browser over WebSocket.
- **High-Contrast Accessibility UI:** Pure-black background with high-contrast green/amber accents, adjustable text size (`20–44 px`), scrollable transcript history, selectable text, and a dedicated live partial caption card.
- **Hold-to-Pause Button (Mic Mode):** Big **"I'M SPEAKING — HOLD TO PAUSE"** button pauses captioning while you talk so your own voice doesn't clutter the transcript, and resumes immediately on release.
- **Optional Phone-Call Automation (Mic Mode):** Toggleable auto-start on active calls, native speakerphone toggle, wake lock, and incoming-call vibration + flashlight alerts.
- **Lazy, Non-Blocking Permissions:** The app launches directly into a working screen without blocking on permission popups. Permissions are requested only when you use a feature that needs them.

## How the App Works

### 1. Call Link Mode (WebSocket Relay)

```mermaid
flowchart LR
    A["KARNA Android App (Host)"] -->|"1. GET /health (wake server)"| R["Relay Server (karna-call-relay.onrender.com)"]
    A -->|"2. POST /api/rooms { lang }"| R
    R -->|"3. { roomId, joinUrl, wsPath }"| A
    A -->|"4. Share joinUrl"| B["Caller Browser (no app)"]
    A <-->|"5. WebSocket /ws?room=ID&role=host"| R
    B <-->|"6. WebSocket /ws?room=ID&role=caller"| R
```

1. **Create Room:** Tapping **CREATE CALL LINK** first pings `GET /health` to wake up the free Render relay server (up to ~45s on a cold start), then sends `POST /api/rooms` with the selected language (`{ "lang": "en-IN" }`).
2. **Share Link:** The relay returns a unique `roomId`, public `joinUrl`, and `wsPath`. You can **Copy** the link or tap **Share Link** to open the Android share sheet.
3. **Live Captions (Caller → You):** When the caller opens the link in Chrome/browser and speaks (or types), the browser streams live captions (`isFinal: false` partials and `isFinal: true` committed lines) over WebSocket to your phone.
4. **Two-Way Replies (You → Caller):** Type a reply and tap **Send reply**, or tap **Speak reply** to dictate via Android speech recognition. The reply is sent over WebSocket with `"speak": true`, and the caller's browser speaks it aloud.
5. **Language Sync & Reconnect:** Changing languages mid-call sends `{ "type": "lang", "lang": "<bcp47>" }` so the caller's recognizer switches automatically. If the WebSocket drops mid-call, the app reconnects automatically after 2 seconds.
6. **End Call:** Tapping **END CALL** sends `{ "type": "hangup" }` and closes the socket cleanly.

### 2. Mic / Face-to-Face Mode

1. Tap **Mic / Face-to-Face** in the top mode bar.
2. For a regular phone call, answer in the Phone app, turn on **Speakerphone**, and open KARNA (or enable **Auto-start on phone calls**).
3. Tap **START CAPTIONS**. KARNA keeps the screen awake (`wakelock_plus`), initializes Android's `SpeechToText` engine, and prefers **on-device offline recognition** for the chosen language. If the offline pack isn't installed, it automatically falls back to the network recognizer.
4. Hold **I'M SPEAKING — HOLD TO PAUSE** while you talk, and release to resume listening immediately.

## Relay Server API & WebSocket Protocol

Default relay URL: `https://karna-call-relay.onrender.com` (editable via **Relay server settings** in the app).

| Endpoint | Purpose |
| --- | --- |
| `GET /health` | Wakes up the relay server; returns `{ "ok": true, "activeRooms": <n> }`. |
| `POST /api/rooms` | Body `{ "lang": "en-IN" }`. Returns `{ "roomId", "joinUrl", "wsPath" }`. |
| `WS /ws?room=<id>&role=host\|caller` | Bidirectional real-time JSON captioning channel (`wss://` for `https://`). |

### WebSocket Messages

| Direction | Payload | Description |
| --- | --- | --- |
| Server → Host | `{ "type": "room", "peerConnected": true\|false, "lang": "..." }` | Initial room state on connect. |
| Server → Host | `{ "type": "peer", "connected": true\|false }` | Caller joined or left the call. |
| Caller → Host | `{ "type": "caption", "text": "...", "isFinal": true\|false, "lang": "..." }` | Live partial or final caption from the caller. |
| Host → Caller | `{ "type": "lang", "lang": "kn-IN" }` | Syncs the active recognition language. |
| Host → Caller | `{ "type": "reply", "text": "...", "speak": true }` | Sends a reply (spoken aloud in caller's browser). |
| Either | `{ "type": "hangup" }` | Ends the call session. |

## Supported Languages

| Language | Locale ID | Short Code |
| --- | --- | --- |
| **English (India)** | `en_IN` | `EN` |
| **Kannada (India)** | `kn_IN` | `KN` |
| **Telugu (India)** | `te_IN` | `TE` |
| **Tamil (India)** | `ta_IN` | `TA` |
| **Hindi (India)** | `hi_IN` | `HI` |
| **Malayalam (India)** | `ml_IN` | `ML` |

> For zero-data offline captions in **Mic / Face-to-Face** mode, download the desired offline packs in **Android Settings → System → Languages → Speech / Google Voice Typing → Offline speech recognition**.

## Permissions (Lazy / Non-Blocking)

| Permission | When Requested | Purpose |
| --- | --- | --- |
| `INTERNET` | Install-time (normal) | Connect to the Call Link relay server and online speech fallback. |
| `RECORD_AUDIO` | Only when tapping **START CAPTIONS** or **Speak reply** | Live microphone captions and spoken replies. |
| `READ_PHONE_STATE` | Only when toggling **Auto-start on phone calls** ON | Detect incoming, active, and ended phone calls. |
| `CAMERA` | Only when toggling **Auto-start on phone calls** ON | Flashlight blink alert on incoming calls. |
| `MODIFY_AUDIO_SETTINGS` | Install-time (normal) | Toggle Android speakerphone during calls. |
| `VIBRATE` | Install-time (normal) | Vibration alert for incoming calls. |

**Call Link mode requires zero runtime permissions** if you only read captions and send typed replies.

## Native Android Platform Channels

Implemented in [`MainActivity.kt`](android/app/src/main/kotlin/com/karna/livecaptions/MainActivity.kt):

- **`com.karna.livecaptions/audio`**
  - `setSpeakerphone({ enable: bool })` — toggles speakerphone (uses `setCommunicationDevice` on Android 12+ / legacy `AudioManager` on older versions).
  - `isSpeakerphoneOn()` — queries current speakerphone routing.
- **`com.karna.livecaptions/text`**
  - `shareText({ text: String, subject?: String })` — opens the native Android share sheet (`Intent.ACTION_SEND`, `text/plain`), with clipboard fallback in Dart.

## Project Structure

```text
KARNA/
├── .github/workflows/
│   └── build-apk.yml          # CI workflow: pub get, analyze, test, release APK
├── android/
│   ├── app/
│   │   ├── build.gradle.kts   # Android build config (com.karna.livecaptions, compileSdk 37)
│   │   └── src/main/
│   │       ├── AndroidManifest.xml
│   │       ├── kotlin/com/karna/livecaptions/MainActivity.kt
│   │       └── res/           # Launcher icon, launch background, dark themes
│   └── gradle/wrapper/        # Gradle 9.3.1 wrapper properties
├── lib/
│   ├── main.dart              # App shell, mode switcher, 6 languages, Mic mode, voice replies
│   └── call_link_view.dart    # Call Link UI, relay HTTP client, WebSocket handler, settings dialog
├── test/
│   └── widget_test.dart       # Widget smoke tests for both modes & all 6 languages
├── analysis_options.yaml      # Strict Dart analyzer & lint rules
└── pubspec.yaml               # Dependencies (Flutter 3.44+, Dart ^3.12.2)
```

## Building & Downloading the APK

### Option 1: GitHub Actions (No Local Setup Needed)
Every push to `main` (or manual trigger via **Actions → Build Karna APK → Run workflow**) runs:
1. `flutter pub get`
2. `flutter analyze`
3. `flutter test`
4. `flutter build apk --release`

Download the built APK from the workflow run under **Artifacts → `karna-release-apk`**.

### Option 2: Build Locally (Flutter 3.44+ & Android SDK)
```bash
flutter create --platforms=android --org com.karna --project-name karna_live_captions .
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```
*(Running `flutter create` populates `gradle-wrapper.jar` and `gradlew` if missing while preserving `lib/`, `MainActivity.kt`, and `AndroidManifest.xml`.)*

The release APK is output to:
`build/app/outputs/flutter-apk/app-release.apk`

## Using a Custom Relay Server

By default, KARNA connects to `https://karna-call-relay.onrender.com`. To point the app at your own server:
1. Open **Call Link** mode.
2. Tap **Relay server settings** (or the gear icon in the top bar).
3. Enter your `http://` or `https://` base URL implementing `GET /health`, `POST /api/rooms`, and `WS /ws?room=<id>&role=host|caller`, then tap **Save**.
4. Tap **Reset** at any time to restore the default server.

## Troubleshooting

- **First Call Link takes 30–45 seconds:** Free-tier Render instances sleep after inactivity. Wait for the wake-up message to finish; subsequent calls connect almost immediately.
- **No voice captions in caller's browser:** Ensure the caller opens the link in **Chrome** (or another browser supporting Web Speech API) and grants microphone permission. Typing replies works in every browser.
- **Offline language pack missing (Mic mode):** KARNA automatically falls back to online recognition. To work fully offline, install the language pack under Android speech settings.
- **Microphone permission permanently denied:** Tap **SETTINGS** in the in-app banner to enable Microphone access for **KARNA Captions**.
