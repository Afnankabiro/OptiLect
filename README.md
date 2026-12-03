# OptiLect

An offline-first, open-source (**GPLv3**) Android app built with Flutter that captures multi-page documents from your camera, lets you crop and black out unwanted regions, recognizes text locally using Tesseract OCR (including **Bangla** and **English**), and reads it aloud using Android's system Text-to-Speech (TTS) engine.

---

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

See [architecture.md](architecture.md) for the full screen map, data model, and design details.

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

## Custom OCR Training Metrics Reference

When training the custom Bangla + English PP-OCRv4 recognition model ([train_bangla_ppocr.ipynb](scripts/train_bangla_ppocr.ipynb)), PaddleOCR logs the following metrics:

| Parameter | Meaning |
| --- | --- |
| `epoch` | Current epoch / total configured epochs (e.g. `[13/18]`). |
| `global_step` | Total optimizer batches processed so far across epochs. |
| `lr` | Current learning rate from the Cosine + warmup schedule. |
| `acc` | **Exact full-line accuracy** (`0.0–1.0`): fraction of lines matched 100% character-for-character (strict—even 1 wrong diacritic marks the line `0`). |
| `norm_edit_dis` | **Character-level similarity** (`0.0–1.0`, `1 - normalized Levenshtein distance`). Best indicator of overall reading accuracy (e.g. `0.80` ≈ ~80%+ character similarity). |
| `CTCLoss` | Loss for the primary CTC recognition head (used at inference in `rec.onnx`). Lower is better. |
| `NRTRLoss` | Loss for the auxiliary NRTR attention head (used during training to guide CTC accuracy; stripped on ONNX export). |
| `loss` | Combined training loss (`CTCLoss + NRTRLoss`). |
| `avg_reader_cost` | Average seconds per batch spent loading/decoding images on CPU. |
| `avg_batch_cost` | Average total seconds per batch (data loading + GPU forward/backward). |
| `avg_samples` | Average batch size over the logging window. |
| `ips` | Training throughput in **images (samples) per second**. |
| `eta` | Estimated time remaining until the final epoch finishes. |
| `max_mem_reserved` / `max_mem_allocated` | Peak GPU VRAM reserved by Paddle / actively allocated by tensors (in MB). |
| `cur metric` / `best metric` | Validation set evaluation results (`acc`, `norm_edit_dis`, `fps`) run every `eval_batch_step` iterations; `best_accuracy` is saved whenever `cur metric` beats `best metric`. |
| `fps` | Validation inference speed (images/sec). |
| `is_float16` | Whether the checkpoint was saved in FP16 (`False` = standard FP32). |
| `best_epoch` / `start_epoch` | Epoch of the best validation checkpoint, and the starting epoch when resuming. |

---

## License

OptiLect is licensed under the **GNU General Public License v3.0 (GPL-3.0-or-later)**. See the `LICENSE` file for details.
