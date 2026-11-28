# OptiLect — Architecture Proposal

## Overview

**OptiLect** is an open-source (GPL-licensed) Flutter Android application that captures multi-page text from camera images using local, offline OCR, supports non-English scripts (such as Bangla), allows users to crop images and black out unwanted regions before OCR, persists scan projects locally, and reads recognized text aloud using Android's system Text-to-Speech (TTS) engine. The app is also structured for future UI localization.

---

## 1. Licensing Strategy (GPLv3)

* **Recommended License:** **GNU GPLv3** (`GPL-3.0-or-later`).
  * Core Android and Flutter ecosystem libraries (such as Tesseract and `flutter_tts`) use **Apache 2.0**, **MIT**, or **BSD-3-Clause**. GPLv3 is compatible with Apache 2.0 (whereas GPLv2-only is not).
* **Why Tesseract instead of Google ML Kit:**
  * Google ML Kit relies on proprietary closed-source binaries, which conflicts with strict GPL/FOSS distribution (e.g., F-Droid).
  * ML Kit Text Recognition v2 does **not** support Bangla (Bengali script), whereas **Tesseract** (Apache 2.0) supports Bangla (`ben`) and 100+ other languages completely offline.

---

## 2. Screen Map & Navigation Flow

Based on the app wireframes, OptiLect consists of **5 primary screens** managed via `go_router`:

```text
/home (Library)
  ├── [Tap Scan Card] ──────────► /reader/:scanId
  ├── [Tap '+' Create] ─────────► /camera
  └── [Tap Settings Gear] ──────► /settings

/camera (Multi-Photo Capture)
  ├── [Tap Home] ───────────────► /home
  ├── [Tap Settings Gear] ──────► /settings
  └── [Tap '✓' Done] ───────────► /editor/:scanId

/editor/:scanId (Crop & Blackout)
  └── [Tap '✓' Confirm] ────────► (Runs OCR) ──► /reader/:scanId

/reader/:scanId (Image/Text + TTS)
  └── [Tap 'Edit'] ─────────────► /editor/:scanId
```

### Screen Responsibilities
1. **Home / Library Screen (`/home`)**
   * Displays a grid of saved scan projects with page thumbnails.
   * Per-card options menu (delete, rename, etc.).
   * Floating/bottom `+` button to start a new capture session, and a Settings gear icon.
2. **Camera Screen (`/camera`)**
   * Live camera viewfinder with shutter button, flash toggle, and Settings shortcut.
   * Bottom-left thumbnail preview with a badge showing the number of photos taken in the current session.
   * Top-left Home button (cancel/return) and top-right `✓` Done button (proceed to editor).
3. **Image Editor Screen (`/editor/:scanId`)**
   * Multi-page editor with page indicator (`1/...`) at top-left and `✓` Confirm button at top-right.
   * **Unified Crop & Blackout Canvas:**
     * Draggable crop handles around the image, plus an `All` button to reset crop to the whole image.
     * **Brush tool** to draw black boxes/strokes over parts of the image to exclude from OCR.
     * **Erase tool** to remove drawn blackouts.
   * Bottom thumbnail strip to switch the active page by swiping/tapping.
   * Confirming composites/burns the blackouts onto the cropped image, runs local Tesseract OCR, saves results, and opens the Reader.
4. **Reader / Playback Screen (`/reader/:scanId`)**
   * Top bar with page indicator (`1/...`) and `Edit` button (returns to Editor with non-destructive crop/blackout state intact).
   * Toggle between **Image View** (default) and **Recognized Text View** (text-only).
   * **TTS Audio Controls:**
     * Speed control (`1x`) adjustable in `0.25x` intervals by swiping up/down.
     * Stop (`■`) and Play/Pause (`▶` / `⏸`) controls.
   * Bottom thumbnail strip to switch between pages.
5. **Settings Screen (`/settings`)**
   * Back navigation to the previous screen.
   * **OCR Languages:** Select active language(s) (e.g., `ben`, `eng`, `ben+eng`) and manage `.traineddata` packs.
   * **TTS Settings:** Configure default speech rate, pitch, voice/language, or open Android system TTS settings.
   * **About:** App version, credits, and GPLv3 license information.

---

## 3. High-Level Architecture & Data Model

A **Feature-First Clean Architecture** keeps hardware, image processing, and persistence isolated from UI widgets:

```text
lib/
├── core/
│   ├── l10n/                 # ARB translation files (app_en.arb, app_bn.arb, ...)
│   ├── router/               # go_router configuration
│   ├── theme/                # App theme & accessibility styling
│   └── services/             # TtsService, FileStorageService, PreferencesService
├── features/
│   ├── library/              # Home grid, scan project CRUD (delete, rename)
│   ├── capture/              # CameraController lifecycle, flash, multi-shot session
│   ├── editor/               # Pure-Flutter Crop + Blackout canvas, image rasterizer
│   ├── ocr/                  # Tesseract isolate wrapper & tessdata management
│   ├── reader/               # Image/Text view toggle, swipe-speed TTS player
│   └── settings/             # OCR language, TTS config, About/GPL info
└── main.dart
```

### Non-Destructive Data Model (for Re-Editing)
Because the Reader screen has an `Edit` button back to the Editor, edits must be stored **non-destructively** per scan project:

* **`ScanProject`**: `id`, `title`, `createdAt`, `updatedAt`, `ocrLanguage`, `pages: List<ScanPage>`
* **`ScanPage`**:
  * `id`, `pageIndex`
  * `originalImagePath` (untouched camera photo)
  * `cropRect` (normalized `0.0–1.0` rectangle; `Rect.fromLTWH(0, 0, 1, 1)` when `All` is selected)
  * `blackouts` (list of normalized shapes/strokes so individual blackouts can be erased later)
  * `processedImagePath` (cropped + blackened image burned in for OCR and Reader display)
  * `recognizedText` (cached OCR output so saved scans open instantly from Home without re-running OCR)

**Local Storage:** Store scan images and a `metadata.json` manifest per project under `getApplicationDocumentsDirectory()/scans/<scanId>/` (optionally indexed with `sqflite` if library size grows large).

---

## 4. Recommended Dependencies & Libraries

| Capability | Recommended Package | License | Notes |
| :--- | :--- | :--- | :--- |
| **State Management** | `flutter_riverpod` (+ `riverpod_annotation`) | MIT | Clean async state (`AsyncNotifier`) for OCR/image tasks and automatic disposal for `CameraController` and `TtsService`. |
| **Navigation** | `go_router` | BSD-3-Clause | Declarative routing across the 5 screens with `scanId` path parameters. |
| **Camera** | `camera` | BSD-3-Clause | Official Flutter camera plugin supporting live preview, flash modes, and multi-photo capture. |
| **Unified Crop & Blackout** | Pure Flutter (`CustomPainter` + `GestureDetector`) + `image` | MIT | **Recommended over `image_cropper`**, because `image_cropper` launches a separate native Android screen that cannot host your blackout brush, erase tool, `All` button, and multi-page thumbnail strip in one view. |
| **Image Rasterization** | `dart:ui` / `image` | BSD / MIT | Runs in a Dart `Isolate` (`compute`) to crop the original image, burn solid `#000000` blackout shapes into the pixels, and apply optional grayscale/contrast preprocessing. |
| **Local OCR** | `tesseract_ocr` | MIT / Apache-2.0 | Wraps **Tesseract4Android** with LSTM support. Supports `ben.traineddata`, `eng.traineddata`, and combined `ben+eng`. |
| **System TTS** | `flutter_tts` | MIT | Bridges to Android's native `android.speech.tts.TextToSpeech` (respects system default engine, voices, and languages). |
| **Localization (i18n)** | `flutter_localizations` + `intl` | BSD-3-Clause | Standard Flutter ARB-based localization (`generate: true` in `pubspec.yaml`). |
| **Settings & Storage** | `shared_preferences`, `path_provider` | BSD-3-Clause | Persists user preferences (OCR language, TTS rate/pitch, UI locale) and manages scan directories and `tessdata`. |

---

## 5. Key Technical Considerations

1. **Unified Editor Canvas & Coordinate Mapping:**
   * Store both crop handles and blackout strokes/boxes in **normalized image coordinates (`0.0` to `1.0`)**. This ensures that screen size, zoom, and aspect ratio never misalign what the user drew from the pixels burned into the image for OCR.
   * Switching pages via the bottom thumbnail strip saves the current page's `cropRect` and `blackouts` in state before loading the next page.
2. **Bangla (`ben`) OCR Accuracy & APK Size:**
   * Tesseract offers `tessdata_fast` (smaller, faster) and `tessdata_best` (higher accuracy for Bangla conjuncts/যুক্তাক্ষর, larger file size).
   * Mixed documents (Bangla + English) work well with `language: 'ben+eng'`.
   * Bundle `eng.traineddata` and `ben.traineddata` in `assets/tessdata/` initially, and design `OcrLanguageRepository` to support downloading additional `.traineddata` files to app storage later.
3. **Non-Blocking OCR & Image Processing:**
   * Rasterizing blackouts, preprocessing, and running Tesseract across multiple pages is CPU-heavy. Execute page processing sequentially or in a background `Isolate` with a progress indicator (`Processing page 1 of N...`).
4. **TTS Speed Gesture & Lifecycle:**
   * On the Reader screen, wrap the `1x` speed pill in a `GestureDetector` (`onVerticalDragUpdate` / `onVerticalDragEnd`) to step speech rate in `0.25x` increments (e.g., `0.5x` to `2.0x`), clamping to valid `flutter_tts` bounds.
   * Wrap `flutter_tts` in a singleton `TtsService` to manage play/pause/stop cleanly when switching pages, and notify the user if Android's system TTS lacks a voice pack for the recognized language.
5. **Camera & Cache Cleanup:**
   * Dispose `CameraController` when leaving `/camera`.
   * When a user deletes a scan from `/home`, delete its entire directory under `scans/<scanId>/` to prevent orphaned image files.
