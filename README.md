# KARNA — Live Captions

High-contrast, zero-cost, real-time live captioning app for Android phone calls and face-to-face conversations using Android's native speech recognizer (`speech_to_text`) with offline-first language pack support.

## Supported Languages (One-Tap Mid-Call Switching)
- **English (India):** `en_IN`
- **Kannada (India):** `kn_IN`
- **Telugu (India):** `te_IN`

> For zero-data offline use, download the **English (India)**, **Kannada (India)**, and **Telugu (India)** offline speech recognition packs in Android Settings -> System -> Languages -> Speech / Google Voice Typing -> Offline speech recognition.

## First-Time Build Steps (on a machine with Flutter 3.44+ & Android SDK)
```bash
flutter create --platforms=android --org com.karna --project-name karna_live_captions .
flutter pub get
flutter analyze
flutter build apk --release
```
*(Running `flutter create` populates the Gradle wrapper binary `gradle-wrapper.jar` and `gradlew` scripts if missing; it preserves `lib/main.dart`, `MainActivity.kt`, and `AndroidManifest.xml`. Review `android/app/build.gradle.kts` afterwards if prompted.)*

The release APK will be generated at:
`build/app/outputs/flutter-apk/app-release.apk`
