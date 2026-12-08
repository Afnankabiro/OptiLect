# OptiLect Roadmap — Next-Gen Offline OCR, Layout, Tables, Math & Multi-Language

OptiLect is an offline-first, GPLv3 Android app for capturing documents, reading them aloud with TTS, and recognizing Bangla + English locally. This roadmap outlines how we can evolve both **OptiLect** (the Flutter/Android app) and **[OptiLect-OCR](https://github.com/Afnankabiro/OptiLect-OCR)** (our custom training repo) by combining **improved custom Bangla/STEM training** with **direct ONNX model imports from PaddleOCR (v3.x / PP-OCRv6 / PP-StructureV3)**.

> **Licensing Compatibility:** PaddleOCR’s pre-trained weights and inference tools are Apache-2.0 licensed, and `onnxruntime-android` is MIT licensed—both are compatible with OptiLect’s **GPLv3** license and 100% offline FOSS distribution.

---

## Current Baseline vs. Target Architecture

| Capability | Current OptiLect (`v1.0.0`) | Target Architecture |
| :--- | :--- | :--- |
| **Text Detection** | Custom `det.onnx` (DBNet) or Tesseract fallback | Upgraded DBNet / `PP-OCRv6` (`PPLCNetV4 + RepLKFPN`) with `DiceBCE` loss |
| **Text Recognition** | `BanglaCRNN-v2` (`rec.onnx` + `bn_dict.txt`) or Tesseract | `LightSVTR` + auxiliary NRTR training for Bangla/STEM; `PP-OCRv6` & `PP-OCRv5` ONNX packs for 50+ other languages |
| **Preprocessing** | Manual 4-point crop + blackout brush + Magic Grayscale | Auto orientation (`0°/90°/180°/270°`), text-line orientation (`0°/180°`), optional page dewarp (`UVDoc`), and auto-suggested crop quad |
| **Layout & Reading Order** | Top-to-bottom, left-to-right box sort (`(top * 50)` then `left`) | `PP-DocLayout-S/M` block detection + column-aware reading order + auto-skip headers/footers/page numbers |
| **Tables & Equations** | Treated as flat text lines | `SLANet_plus` table structure (HTML/Markdown + row-by-row TTS) + math formula recognition (LaTeX + Math-to-Speech) |
| **Model Management** | Hardcoded 3-file ONNX bundle (`det.onnx`, `rec.onnx`, `bn_dict.txt`) | Manifest-driven multi-pack `OcrModelManager` with per-language/module downloads |

---

## 1. Training Our Bangla + English + STEM Model Better (`OptiLect-OCR`)

Neither **PP-OCRv6** (50 languages: CN, TC, EN, JP + 46 Latin) nor **PaddleOCR-VL** (109 languages) includes **Bangla (`ben`)** out of the box. Training and improving our own Bangla model remains OptiLect’s core differentiator—and we can adopt PaddleOCR’s latest architectural and training techniques directly inside `OptiLect-OCR`:

### A. Recognition Model Architecture (`BanglaCRNN-v2` → `BanglaSVTR`)
1. **Replace/Upgrade the Backbone (`PPLCNetV4`-style MetaFormer blocks):**
   * Use `RepDWConv` (`3×3 + 1×1 + identity` reparameterized at export) + ChannelMixer (`Expand 2× → GELU → Compress` with residual connections) and **asymmetric `(2, 1)` strides** in later stages so height shrinks while horizontal width is preserved for dense Bangla conjuncts (*যুক্তাক্ষর*) and matras (*কার* / *ফলা*).
2. **Add an `EncoderWithLightSVTR` Neck:**
   * Combine local context (`1×7` depthwise convolution) with **1–2 lightweight Transformer self-attention layers** and additive skip connections (like `PP-OCRv6`). Pure BiLSTMs struggle with long horizontal dependencies and broken glyphs; local-global mixing improves accuracy on long words and mixed `ben+eng` lines.
3. **Train with Dual-Head Supervision (CTC + Auxiliary NRTR):**
   * Attach an **NRTR attention decoder head** alongside the primary **CTC head** during training (`CTCLoss + NRTRLoss`), then **strip the NRTR head during ONNX export**. You get sharper feature representations and better conjunct/diacritic accuracy at **zero extra inference latency** on Android.
4. **Knowledge Distillation & Deep Mutual Learning (DML):**
   * Train a larger teacher model (wider backbone + 2–4 SVTR layers) and distill logits/features into a compact mobile student (`~4–15 MB` `rec.onnx`), or use PaddleOCR-style Deep Mutual Learning between two student variants.
5. **Input Resolution & Padding Discipline:**
   * Standardize on **height = 48 px** with aspect-ratio-preserving resize (`PP-OCRv4/v5/v6` standard, up from 32 px), which gives vertical breathing room for upper/lower Bangla diacritics (*উ-কার*, *ঊ-কার*, *রেফ*, *চন্দ্রবিন্দু*).

### B. Detection Model Improvements (`det.onnx`)
* **Adopt `RepLKFPN` + Auxiliary Deep Supervision + `DiceBCE` Loss (`PP-OCRv6` style):**
  * Replace standard FPN with dilated `7×7` reparameterizable depthwise convolutions (`RepLKFPN` uses fewer parameters than `RSEFPN` while expanding the receptive field for wide Bangla lines).
  * Train with `DiceLoss + Focal/BCE` and auxiliary heads at `P2/P3/P4` to prevent broken line splits on wide gaps or curved book pages.
* **Alternative:** Fine-tune `PP-OCRv5_mobile_det` (`4.7 MB`) or `PP-OCRv6_tiny_det` / `PP-OCRv6_small_det` directly on curved/low-light Bangla book pages using PaddleOCR/PaddleX, then export via `paddlex --paddle2onnx`.

### C. Data & Evaluation Strategy
* **Targeted Bangla Synthetic Data:** Use tools like `SynthTIGER` or `text_renderer` with Bangla Unicode shaping (`HarfBuzz`/`Raqm` so conjuncts render accurately!), realistic paper textures, spine curvature, uneven smartphone shadows, JPEG compression, and motion blur.
* **Hard-Sample Mining:** Collect validation failures (especially `হসন্ত` conjuncts, `ড়/ঢ়/য়`, `০-৯` vs English digits, punctuation, and STEM symbols `±, ∑, √, θ, °`) and oversample them.
* **Segmented Benchmarks:** Track `val_acc` and `norm_edit_dis` separately across:
  1. Clean printed Bangla
  2. Mixed Bangla + English
  3. Curved / shadowed smartphone captures
  4. STEM / numeric / symbol-heavy lines

---

## 2. Models We Can Directly Import from PaddleOCR (ONNX Runtime)

PaddleOCR v3.x provides `paddlex --paddle2onnx` (plus pre-converted ONNX models in `deploy/ppocr-android`) that run directly on `onnxruntime-android`.

### A. Verified ONNX-Compatible Utility & Document Parsing Models

| Module | Recommended PaddleOCR Model | Size | CPU Time* | What It Gives OptiLect |
| :--- | :--- | :--- | :--- | :--- |
| **Page Orientation** | `PP-LCNet_x1_0_doc_ori` | 7.0 MB | ~3.2 ms | Auto-rotates `0° / 90° / 180° / 270°` photos before OCR so sideways/upside-down pages never fail. |
| **Text-Line Orientation** | `PP-LCNet_x0_25_textline_ori` | 0.96 MB | ~2.4 ms | Detects `0°` vs `180°` upside-down cropped lines before recognition. |
| **Page Unwarping** | `UVDoc` | 30.3 MB | ~870 ms (server CPU) | Optional "Rectify Curved Page" toggle for thick books and wrinkled receipts. |
| **Layout Detection** | `PP-DocLayout-S` / `PP-DocLayout-M` | 4.8 MB / 22.6 MB | ~18.5 ms / ~43.4 ms | Detects 23 region classes: `title`, `text`, `header`, `footer`, `page number`, `table`, `formula`, `figure`, `caption`, `sidebar`. |
| **Table Classifier** | `PP-LCNet_x1_0_table_cls` | 6.6 MB | ~3.2 ms | Distinguishes wired vs. wireless tables before structure parsing. |
| **Table Structure** | `SLANet_plus` | 6.9 MB | ~41.8 ms | Predicts HTML table structure + cell bounding boxes (`63.69%` acc on complex tables) for row-by-row TTS & Markdown export. |
| **Table Cell Det (Optional)** | `RT-DETR-L_wired_table_cell_det` / `wireless` | 124 MB | ~402 ms | High-accuracy cell localization for dense financial/academic tables (optional downloadable pack). |

*\*CPU timings are PaddleOCR’s reference server-CPU benchmarks; on-device Android latency with NNAPI/XNNPACK should be profiled per model.*

> **Important Note on Layout + Reading Order:** `PP-DocLayout-S/M` (`PicoDet`) run fast on mobile ONNX Runtime and give exact bounding boxes + classes. Pair them with a deterministic **XY-cut / column-clustering reading-order algorithm** in Kotlin/Dart to handle multi-column newspapers, textbooks, and sidebars cleanly. (Newer `PP-DocLayoutV4` adds built-in D²RO reading order + deformation estimation; evaluate its ONNX exportability before adopting on Android.)

### B. Multi-Language Expansion (Direct Imports)

Instead of relying on Tesseract for non-Bangla languages, `OcrModelManager` can offer downloadable PaddleOCR ONNX packs:

1. **Universal 50-Language Pack (`PP-OCRv6`):**
   * `PP-OCRv6_tiny` (`4.4 MB` rec) or `PP-OCRv6_small` (`20.4 MB` rec) + `PP-OCRv6_tiny_det` / `small_det`.
   * Covers **English, Simplified/Traditional Chinese, Japanese, and 46 Latin-script languages** (French, Spanish, German, Portuguese, Indonesian, Malay, Turkish, Vietnamese, etc.) in **one unified model** (note: `tiny` supports 49 languages, excluding Japanese).
2. **Regional Script Packs (`PP-OCRv5` Mobile, ~7.5–14 MB each):**
   * **South Asian / Indic:** `devanagari_PP-OCRv5_mobile_rec` (7.5 MB — Hindi, Marathi, Nepali, Sanskrit), `ta_PP-OCRv5_mobile_rec` (7.5 MB — Tamil), `te_PP-OCRv5_mobile_rec` (7.5 MB — Telugu).
   * **Middle Eastern / Other:** `arabic_PP-OCRv5_mobile_rec` (7.6 MB — Arabic, Urdu, Persian), `th_PP-OCRv5_mobile_rec` (7.5 MB — Thai), `el_PP-OCRv5_mobile_rec` (7.5 MB — Greek), `cyrillic_PP-OCRv5_mobile_rec` (7.7 MB — Russian, Ukrainian), `korean_PP-OCRv5_mobile_rec` (14 MB — Korean), `eslav_PP-OCRv5_mobile_rec` (14 MB), `latin_PP-OCRv5_mobile_rec` (14 MB).

---

## 3. Equations / Math Formulas, Charts & New Models to Train

### Why Formula Recognition Needs a Different Strategy
In PaddleOCR v3.x, **`PP-FormulaNet`, `PP-FormulaNet_plus`, `UniMERNet`, and `LaTeX_OCR_rec` do NOT support PaddleOCR’s `onnxruntime` engine** (`99 MB – 1,530 MB` autoregressive ViT/Swin + Transformer decoders). They cannot simply be dropped into `OnnxOcrEngine.kt` with a single `session.run()` call.

### Practical Paths for Equations & STEM in OptiLect
1. **Path A — Custom Lightweight STEM Formula Model (`OptiLect-OCR`):**
   * Train a compact encoder + CTC/tiny-decoder formula model (or split encoder/KV-cached decoder ONNX with INT8 quantization) focused on high-school/university math (`\frac`, `\sqrt`, superscripts/subscripts, Greek symbols, integrals/sums) so it stays `<40 MB` and runs offline on Android.
2. **Path B — Split ONNX Export of `LaTeX_OCR_rec` (99 MB) or `PP-FormulaNet-S` (224 MB):**
   * Export the vision encoder and autoregressive decoder as two ONNX graphs (with `onnxruntime-genai` or a lightweight Kotlin decoding loop) as an optional downloadable "STEM Math Pack."
3. **Path C — Optional Self-Hosted Server Mode (Power Users):**
   * Allow users to point OptiLect at their own self-hosted **PP-StructureV3**, **PaddleOCR-VL-0.9B**, or **HPD-Parsing** server over LAN/HTTPS for heavy PDFs, charts (`PP-Chart2Table`), and complex equations—while keeping 100% offline on-device mode as the default.
4. **LaTeX-to-Speech ("MathSpeak") Adapter:**
   * Regardless of which backend produces LaTeX, add a Dart post-processor that converts LaTeX into natural spoken phrases for `TtsService` (e.g., `\frac{a+b}{2}` → *"a plus b over 2"*) and renders visual equations in the Reader screen.

---

## 4. Phased Implementation Plan

### Phase 1 — App Architecture & Pipeline Foundations
- [x] **Manifest-Driven `OcrModelManager`:** Replaced the hardcoded `['det.onnx', 'rec.onnx', 'bn_dict.txt']` layout in `OcrModelManager` & `OcrService` with per-pack folders (`models/<packId>/manifest.json`, `OcrPackManifest`) supporting multiple languages, preprocessing parameters (height 48/64, mean/std), model versioning, and legacy `onnx_models/` fallback.
- [x] **Upgrade `onnxruntime-android`:** Bumped `com.microsoft.onnxruntime:onnxruntime-android` in `android/app/build.gradle.kts` from `1.20.0` to `1.21.1` *(on-device INT8 benchmarking still pending)*.
- [x] **Auto Page & Line Orientation:** Added `doc_ori.onnx` (`0°/90°/180°/270°`) and `textline_ori.onnx` (`0°/180°`) inference hooks in `OnnxOcrEngine.kt` *(awaiting exported `.onnx` release assets)*.
- [x] **Tesseract Language Expansion (Quick Win):** Added `hin`, `ara`, `urd`, `tam`, `fra`, `spa`, and `deu` to `OcrModelManager.supportedModels` and the Settings language picker.

### Phase 2 — Bangla + Multi-Language Model Upgrades
- [ ] **Bangla Model v3 (`OptiLect-OCR`):** `BanglaSVTR` (`models/bangla_svtr.py`, `train_bangla_svtr.ipynb`) and `DBNetRepLK` (`models/replk_dbnet.py`, `train_det_replk.ipynb`) are implemented. The first exported v3 recognizer matched v2 on clean synthetic lines but degraded badly on a real dense two-column textbook page (small print, dotted leaders, Bengali glosses/page numbers; 2026-12-08), and the shipped `ben_eng_v3.zip` contains no `det.onnx`. The app now resolves detector and recognizer packs independently, defaults Bangla+English recognition to the v2 pack, and lets users select the v3 recognizer in Settings. *Retrain v3 with the new small-print/index-line data in `OptiLect-OCR`, gate promotion on a real-photo benchmark vs v2, then upload a complete pack (incl. RepLK `det.onnx`).*
- [ ] **Import `PP-OCRv6_tiny` / `PP-OCRv6_small` ONNX Packs:** `export_paddle_onnx.ipynb` exporter is ready; *awaiting release upload and Settings catalog entries*.
- [ ] **Import `PP-OCRv5` Regional Script Packs:** Added `ppocrv5_latin`, `ppocrv5_devanagari`, `ppocrv5_arabic`, `ben_eng_v3`, and `layout_v1` zip-pack entries to `OcrModelManager.builtInCatalog` (pointing to `onnx-packs-v3`) and mapped OCR languages to Android `TtsService.localeForOcrLanguage` locales; *awaiting release publish from draft*.

### Phase 3 — Layout Analysis, Reading Order & Tables (`PP-StructureV3` on Mobile)
- [x] **Layout Detection (`PP-DocLayout-S`):** `OnnxOcrEngine.kt` now runs `layout.onnx` (480×480 stretch resize, ImageNet normalization, `scale_factor=[480/H, 480/W]`, score ≥ 0.5, 23-class labels with `number`→`page_number`), XY-cut sorts the blocks, assigns each OCR line to its smallest containing/overlapping (or nearest) block, and returns per-line block fields that Dart uses to emit lines block-by-block in native block order (rebuilding text/offsets) and group them into persisted `LayoutBlock`s (feeding TTS noise-skipping and export). The shared XY-cut picks the widest gap per level and excludes >60%-wide boxes from gap accumulation so merged cross-column lines cannot bridge the gutter. The layout pack resolves independently of detector/recognizer packs; blocks with no OCR lines are currently dropped. *On-device validation pending (needs a local APK build; contract verified on desktop against the exported model).* `PP-DocLayout-M` remains a drop-in upgrade path via the same manifest field.
- [x] **Smart Reading Order & Noise Filtering:** Implemented recursive XY-cut column-aware sorting (`sortReadingOrderXYCut`) in `OnnxOcrEngine.kt` and added a Settings toggle (`skipLayoutNoise`) to **auto-skip headers, footers, and page numbers** during TTS playback and export.
- [x] **Structured `ScanPage` Data Model:** Extended `ScanPage` in `lib/core/models/scan_project.dart` with `LayoutBlock` entries (`type`, `readingOrder`, `box`, `text`, `html`, `latex`, `isSkippableNoise`) while staying backwards-compatible with existing saved JSON scans.
- [ ] **Table Recognition (`SLANet_plus` + `PP-LCNet_x1_0_table_cls`):** Crop detected `table` blocks, run `SLANet_plus` (6.9 MB) + cell OCR, render clean tables in Reader view, and add **Row-by-Row TTS Narration** (e.g., *"Row 1, Column Price: 50 Taka"*).
- [x] **Export Formats:** Added **Markdown / HTML / Plain Text** export (`DocumentExporter` + Reader AppBar export menu) from structured `LayoutBlock` output (with `recognizedText` fallback).

### Phase 4 — Page Rectification, Equations & Optional Companion Server
- [ ] **Optional Page Dewarping (`UVDoc`):** Add a "Flatten Curved Page" pre-processing toggle using `UVDoc` (30.3 MB) for thick books, plus auto-edge `CropQuad` suggestions in `/editor/:scanId`.
- [ ] **STEM Equation Recognition:** Implement on-device quantized/split formula recognition (or custom lightweight formula ONNX) + **LaTeX-to-Speech** normalization for `TtsService` and math rendering in Reader view.
- [ ] **Optional Self-Hosted Backend Connector:** Add an opt-in Settings toggle to delegate heavy multi-column PDFs, charts, and complex formulas to a user-owned `PP-StructureV3` / `PaddleOCR-VL` / `HPD-Parsing` server, keeping offline mode strictly default.
