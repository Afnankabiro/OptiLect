<p align="center">
  <img src="android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" alt="OptiLect icon" width="112" />
</p>

<h1 align="center">OptiLect</h1>

An offline-first, open-source (**GPLv3**) Android app built with Flutter that captures multi-page documents from your camera, lets you crop and black out unwanted regions, recognizes text locally using Tesseract OCR (or using hardware accelerated ONNX models for better accuracy), and reads it aloud using Android's system Text-to-Speech (TTS) engine.

---
## Download
Go to [Releases](https://github.com/Afnankabiro/OptiLect/releases) to download the latest version of the app

## Features

* **100% Offline OCR:** Powered locally by Tesseract (`Tesseract4Android`) with bundled `eng.traineddata` and `ben.traineddata` models (supports `ben`, `eng`, and mixed `ben+eng` documents—no cloud APIs or proprietary SDKs).
* **Multi-Page Camera Capture:** Snap multiple pages in one session with flash toggle and live photo count preview.
* **Non-Destructive Crop & Blackout Redaction:**
  * Drag crop handles or tap **All** to select the full image.
  * Use the **Blackout** brush (and **Erase** tool) to mask out headers, margins, or unwanted text—black boxes are burned into the processed image before OCR runs.
  * Re-open any saved scan in **Edit** mode at any time to adjust crops or blackouts and re-run OCR.
* **Reader & System TTS Playback:**
  * Switch between the **Processed Image** view and **Recognized Text** view per page.
  * Play, pause, or stop audio using your device's system default TTS engine.
  * Adjust playback speed (`0.5x`–`2.0x`) in `0.25x` increments by swiping up/down on the speed control.
* **Local Scan Library:** Saved multi-page scans persist locally on-device for instant re-reading.
* **Localization-Ready:** Built with Flutter ARB localization (`app_en.arb`, `app_bn.arb`) for translating the UI into additional languages.

---

## Tech Stack

* **Framework:** Flutter (Dart)
* **State Management & Routing:** `flutter_riverpod`, `go_router`
* **Camera & Image Processing:** `camera`, `image`
* **Offline OCR:** `tesseract_ocr` (`tessdata_fast` models)
* **Text-to-Speech:** `flutter_tts` (Android `TextToSpeech`)
* **Storage & Preferences:** `path_provider`, `shared_preferences`

See [architecture.md](architecture.md) for the full screen map, data model, and design details, and [roadmap.md](roadmap.md) for the OCR, layout, math, and multi-language roadmap.

---

## Development & Building

### Local Checks (Low-RAM Friendly)
```bash
flutter pub get
flutter gen-l10n
flutter analyze --no-fatal-infos
flutter test
```

### Android APK Builds (GitHub Actions CI)
Android release APKs are built automatically on GitHub Actions via [.github/workflows/build-apk.yml](.github/workflows/build-apk.yml):
* **Pushes / PRs:** Builds an `arm64-v8a` release APK artifact.
* **Version tags (`v*`):** Builds split-per-ABI release APKs (`flutter build apk --release --split-per-abi`) and attaches them to a GitHub Release.

To build locally on a machine with the Android SDK installed:
```bash
flutter build apk --release --split-per-abi
```

---

## Custom OCR Training (`OptiLect-OCR`)

Custom Bangla + English + STEM recognition models are trained in the standalone [OptiLect-OCR](https://github.com/Afnankabiro/OptiLect-OCR) repository using PyTorch (**`BanglaCRNN-v2`**) and exported to `rec.onnx` + `bn_dict.txt` for ONNX Runtime on Android.

| Metric | Meaning |
| --- | --- |
| `Epoch` | Current epoch / total configured epochs (e.g. `[12/25]`). |
| `loss` | Average `CTCLoss` across the epoch (computed in FP32; lower is better). |
| `val_acc` | **Exact full-line accuracy** (`0.0–1.0`): fraction of validation lines matched 100% character-for-character. |
| `norm_edit_dis` | **Character-level similarity** (`0.0–1.0`, `1 - normalized Levenshtein distance`). Best gauge of overall reading quality. |
| `samples/s` | Training throughput in **images per second** (with `BF16` AMP + in-RAM caching). |

---

## License

OptiLect is licensed under the **GNU General Public License v3.0 (GPL-3.0-or-later)**. See the `LICENSE` file for details.
