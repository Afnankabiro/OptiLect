package com.optilect.optilect

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.graphics.RectF
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.ArrayDeque
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Runs offline DBNet text-line detection + CRNN recognition via ONNX Runtime
 * with Android NNAPI (GPU/NPU) acceleration when available.
 */
class OnnxOcrEngine {
    private data class PackConfig(
        val detFile: String = "det.onnx",
        val recFile: String = "rec.onnx",
        val dictFile: String = "bn_dict.txt",
        val docOriFile: String? = null,
        val textlineOriFile: String? = null,
        val layoutFile: String? = null,
        val recInputHeight: Int = 64,
        val recMaxWidth: Int = 1024,
        val recMean: FloatArray = floatArrayOf(0.485f, 0.456f, 0.406f),
        val recInvStd: FloatArray = floatArrayOf(1f / 0.229f, 1f / 0.224f, 1f / 0.225f),
        val spaceAtEnd: Boolean = true,
        val useBanglaCleanup: Boolean = true,
        val detMaxSide: Int = 1280,
        val detMean: FloatArray = floatArrayOf(0.485f, 0.456f, 0.406f),
        val detInvStd: FloatArray = floatArrayOf(1f / 0.229f, 1f / 0.224f, 1f / 0.225f),
    )

    private val env: OrtEnvironment = OrtEnvironment.getEnvironment()
    private var detSession: OrtSession? = null
    private var recSession: OrtSession? = null
    private var docOriSession: OrtSession? = null
    private var textlineOriSession: OrtSession? = null
    private var layoutSession: OrtSession? = null
    private var dictionary: List<String> = emptyList()
    private var packConfig: PackConfig = PackConfig()
    private var loadedDir: String? = null

    private fun parsePackConfig(modelDir: String): PackConfig {
        val manifestFile = File(modelDir, "manifest.json")
        if (!manifestFile.exists()) return PackConfig()
        return try {
            val json = JSONObject(manifestFile.readText(Charsets.UTF_8))
            val files = json.optJSONObject("files")
            val rec = json.optJSONObject("recConfig")
            val det = json.optJSONObject("detConfig")

            fun parseFloats(arr: org.json.JSONArray?, fallback: FloatArray): FloatArray {
                if (arr == null || arr.length() != 3) return fallback
                return floatArrayOf(
                    arr.optDouble(0, fallback[0].toDouble()).toFloat(),
                    arr.optDouble(1, fallback[1].toDouble()).toFloat(),
                    arr.optDouble(2, fallback[2].toDouble()).toFloat(),
                )
            }

            fun toInvStd(std: FloatArray): FloatArray = floatArrayOf(
                1f / max(1e-6f, std[0]),
                1f / max(1e-6f, std[1]),
                1f / max(1e-6f, std[2]),
            )

            val recMean = parseFloats(rec?.optJSONArray("mean"), floatArrayOf(0.485f, 0.456f, 0.406f))
            val recStd = parseFloats(rec?.optJSONArray("std"), floatArrayOf(0.229f, 0.224f, 0.225f))
            val detMean = parseFloats(det?.optJSONArray("mean"), floatArrayOf(0.485f, 0.456f, 0.406f))
            val detStd = parseFloats(det?.optJSONArray("std"), floatArrayOf(0.229f, 0.224f, 0.225f))

            PackConfig(
                detFile = files?.optString("det", "det.onnx")?.ifEmpty { "det.onnx" } ?: "det.onnx",
                recFile = files?.optString("rec", "rec.onnx")?.ifEmpty { "rec.onnx" } ?: "rec.onnx",
                dictFile = files?.optString("dict", "bn_dict.txt")?.ifEmpty { "bn_dict.txt" } ?: "bn_dict.txt",
                docOriFile = files?.optString("docOri")?.ifEmpty { null },
                textlineOriFile = files?.optString("textlineOri")?.ifEmpty { null },
                layoutFile = files?.optString("layout")?.ifEmpty { null },
                recInputHeight = rec?.optInt("inputHeight", 64) ?: 64,
                recMaxWidth = rec?.optInt("maxWidth", 1024) ?: 1024,
                recMean = recMean,
                recInvStd = toInvStd(recStd),
                spaceAtEnd = rec?.optBoolean("spaceAtEnd", true) ?: true,
                useBanglaCleanup = rec?.optBoolean("useBanglaCleanup", true) ?: true,
                detMaxSide = det?.optInt("maxSide", 1280) ?: 1280,
                detMean = detMean,
                detInvStd = toInvStd(detStd),
            )
        } catch (_: Exception) {
            PackConfig()
        }
    }

    private fun createCpuOptions(threads: Int): OrtSession.SessionOptions {
        return OrtSession.SessionOptions().apply {
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            setIntraOpNumThreads(threads)
            setInterOpNumThreads(1)
            try {
                addXnnpack(mapOf("intra_op_num_threads" to threads.toString()))
            } catch (_: Exception) {
                // Fall back to default CPU execution if XNNPACK is unavailable.
            }
        }
    }

    private fun ensureLoaded(modelDir: String, detModelDir: String? = null, layoutModelDir: String? = null) {
        val effectiveDetDir = detModelDir ?: modelDir
        val effectiveLayoutDir = layoutModelDir ?: modelDir
        val cacheKey = "$effectiveDetDir|$modelDir|$effectiveLayoutDir"
        if (loadedDir == cacheKey && detSession != null && recSession != null) {
            return
        }
        close()

        // Detector and recognizer may come from different packs (e.g. v3
        // detector assets with the v2 recognizer): load each manifest from
        // its own pack directory and merge into a single runtime config.
        val recCfg = parsePackConfig(modelDir)
        val detCfg = parsePackConfig(effectiveDetDir)
        val layoutCfg = parsePackConfig(effectiveLayoutDir)
        val cfg = PackConfig(
            detFile = detCfg.detFile,
            recFile = recCfg.recFile,
            dictFile = recCfg.dictFile,
            docOriFile = recCfg.docOriFile,
            textlineOriFile = recCfg.textlineOriFile,
            layoutFile = layoutCfg.layoutFile ?: recCfg.layoutFile,
            recInputHeight = recCfg.recInputHeight,
            recMaxWidth = recCfg.recMaxWidth,
            recMean = recCfg.recMean,
            recInvStd = recCfg.recInvStd,
            spaceAtEnd = recCfg.spaceAtEnd,
            useBanglaCleanup = recCfg.useBanglaCleanup,
            detMaxSide = detCfg.detMaxSide,
            detMean = detCfg.detMean,
            detInvStd = detCfg.detInvStd,
        )
        val detFile = File(effectiveDetDir, cfg.detFile)
        val recFile = File(modelDir, cfg.recFile)
        val dictFile = File(modelDir, cfg.dictFile)
        require(detFile.exists() && recFile.exists() && dictFile.exists()) {
            "Missing ONNX model files in $modelDir"
        }

        val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 6)
        val recOpts = createCpuOptions(threads)
        val detOpts = OrtSession.SessionOptions().apply {
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            setIntraOpNumThreads(threads)
            setInterOpNumThreads(1)
            try {
                addNnapi()
            } catch (_: Exception) {
                try {
                    addXnnpack(mapOf("intra_op_num_threads" to threads.toString()))
                } catch (_: Exception) {
                    // Fall back to default CPU execution.
                }
            }
        }

        detSession = env.createSession(detFile.absolutePath, detOpts)
        recSession = env.createSession(recFile.absolutePath, recOpts)

        val docOriPath = cfg.docOriFile?.let { File(modelDir, it) }
            ?: File(modelDir, "doc_ori.onnx").takeIf { it.exists() }
        if (docOriPath != null && docOriPath.exists()) {
            docOriSession = env.createSession(docOriPath.absolutePath, createCpuOptions(threads))
        }

        val lineOriPath = cfg.textlineOriFile?.let { File(modelDir, it) }
            ?: File(modelDir, "textline_ori.onnx").takeIf { it.exists() }
        if (lineOriPath != null && lineOriPath.exists()) {
            textlineOriSession = env.createSession(lineOriPath.absolutePath, createCpuOptions(threads))
        }

        // Layout analysis is optional: a missing/unsupported layout model
        // must never break plain OCR, so creation failures are swallowed.
        val layoutPath = cfg.layoutFile?.let { name ->
            val inLayoutDir = File(effectiveLayoutDir, name)
            if (inLayoutDir.exists()) inLayoutDir
            else File(modelDir, name).takeIf { it.exists() }
        }
        if (layoutPath != null) {
            try {
                layoutSession = env.createSession(
                    layoutPath.absolutePath,
                    createCpuOptions(threads),
                )
            } catch (e: Exception) {
                Log.w(
                    "OnnxOcrEngine",
                    "Failed to load layout model ${layoutPath.name}; continuing without layout",
                    e,
                )
                layoutSession = null
            }
        }

        dictionary = dictFile.readLines(Charsets.UTF_8).filter { it.isNotEmpty() }
        packConfig = cfg
        loadedDir = cacheKey
    }

    private fun rotateBitmap(src: Bitmap, degrees: Float): Bitmap {
        if (degrees == 0f) return src
        val matrix = Matrix().apply { postRotate(degrees) }
        return Bitmap.createBitmap(src, 0, 0, src.width, src.height, matrix, true)
    }

    private fun classifyOrientation(session: OrtSession, bitmap: Bitmap, targetW: Int, targetH: Int): Int {
        val resized = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        resized.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        if (resized != bitmap) resized.recycle()

        val planeSize = targetW * targetH
        val arr = FloatArray(3 * planeSize)
        val inv255 = 1f / 255f
        for (i in 0 until planeSize) {
            val c = pixels[i]
            arr[i] = (((c shr 16) and 0xFF) * inv255 - 0.485f) / 0.229f
            arr[planeSize + i] = (((c shr 8) and 0xFF) * inv255 - 0.456f) / 0.224f
            arr[2 * planeSize + i] = ((c and 0xFF) * inv255 - 0.406f) / 0.225f
        }
        val buf = ByteBuffer.allocateDirect(arr.size * 4)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
            .apply { put(arr); rewind() }

        val inputName = session.inputNames.first()
        val tensor = OnnxTensor.createTensor(env, buf, longArrayOf(1, 3, targetH.toLong(), targetW.toLong()))
        return tensor.use { t ->
            session.run(mapOf(inputName to t)).use { outputs ->
                val outTensor = outputs[0] as OnnxTensor
                val fb = outTensor.floatBuffer
                var bestIdx = 0
                var bestVal = Float.NEGATIVE_INFINITY
                var idx = 0
                while (fb.hasRemaining()) {
                    val v = fb.get()
                    if (v > bestVal) {
                        bestVal = v
                        bestIdx = idx
                    }
                    idx++
                }
                bestIdx
            }
        }
    }

    fun recognize(imagePath: String, modelDir: String, detModelDir: String? = null, layoutModelDir: String? = null): List<Map<String, Any>> {
        ensureLoaded(modelDir, detModelDir, layoutModelDir)
        val det = detSession!!
        val rec = recSession!!
        val cfg = packConfig

        val rawBitmap = BitmapFactory.decodeFile(imagePath)
            ?: throw IllegalStateException("Unable to decode image: $imagePath")

        var bitmap = rawBitmap
        docOriSession?.let { ori ->
            val clsIdx = classifyOrientation(ori, rawBitmap, 224, 224)
            val degrees = when (clsIdx) {
                1 -> 270f
                2 -> 180f
                3 -> 90f
                else -> 0f
            }
            if (degrees != 0f) {
                bitmap = rotateBitmap(rawBitmap, degrees)
            }
        }

        try {
            val rawLines = detectLines(det, bitmap, cfg)
            if (rawLines.isEmpty()) return emptyList()

            // Optional PP-DocLayout analysis on the same (possibly rotated)
            // bitmap the line boxes are normalized against.
            val layoutBoxes =
                if (layoutSession != null) detectLayoutBlocks(bitmap) else emptyList()

            // DBNet sometimes merges same-row text from both columns into
            // one wide detection (dense textbook pages). Splitting those at
            // the layout gutter *before* recognition keeps each column's
            // text separate; a post-hoc text split would be unreliable.
            val lines = splitLinesAtLayoutGutter(rawLines, layoutBoxes)
            Log.d(
                "OnnxOcrEngine",
                "detected=${rawLines.size} layout=${layoutBoxes.size} " +
                    "linesAfterGutterSplit=${lines.size}",
            )

            val bmpW = bitmap.width
            val bmpH = bitmap.height
            val pagePixels = IntArray(bmpW * bmpH)
            bitmap.getPixels(pagePixels, 0, bmpW, 0, 0, bmpW, bmpH)
            val prepared = ArrayList<PreparedLine>(lines.size)

            for ((idx, line) in lines.withIndex()) {
                if (line.isCurved) {
                    prepareDewarpedLine(idx, line, pagePixels, bmpW, bmpH, cfg)?.let { prepared.add(it) }
                } else {
                    val box = line.box
                    val left = (box.left * bmpW).roundToInt().coerceIn(0, bmpW - 1)
                    val top = (box.top * bmpH).roundToInt().coerceIn(0, bmpH - 1)
                    val right = (box.right * bmpW).roundToInt().coerceIn(left + 1, bmpW)
                    val bottom = (box.bottom * bmpH).roundToInt().coerceIn(top + 1, bmpH)
                    var crop = Bitmap.createBitmap(bitmap, left, top, right - left, bottom - top)
                    try {
                        textlineOriSession?.let { lineOri ->
                            if (classifyOrientation(lineOri, crop, 160, 80) == 1) {
                                val rotated = rotateBitmap(crop, 180f)
                                crop.recycle()
                                crop = rotated
                            }
                        }
                        prepareFlatLine(idx, box, crop, cfg)?.let { prepared.add(it) }
                    } finally {
                        crop.recycle()
                    }
                }
            }
            if (prepared.isEmpty()) return emptyList()

            // Sort by width so batched lines share similar lengths with minimal zero-padding.
            val decoded = arrayOfNulls<String>(lines.size)
            val byWidth = prepared.sortedBy { it.targetW }
            val batchSize = 4
            for (start in byWidth.indices step batchSize) {
                val batch = byWidth.subList(start, min(start + batchSize, byWidth.size))
                val texts = recognizeBatch(rec, batch, cfg)
                for (i in batch.indices) {
                    decoded[batch[i].index] = texts[i]
                }
            }

            val results = mutableListOf<Map<String, Any>>()
            for (i in lines.indices) {
                val text = decoded[i].orEmpty()
                if (text.isNotBlank()) {
                    val line = lines[i]
                    val box = line.box
                    val entry = mutableMapOf<String, Any>(
                        "text" to text,
                        "left" to box.left.toDouble(),
                        "top" to box.top.toDouble(),
                        "right" to box.right.toDouble(),
                        "bottom" to box.bottom.toDouble(),
                    )
                    if (line.isCurved) {
                        entry["polygon"] = buildCurvedPolygon(line)
                    }
                    if (layoutSession != null) {
                        val blockIdx = assignLayoutBlock(box, layoutBoxes)
                        entry["blockIndex"] = blockIdx.toDouble()
                        if (blockIdx >= 0) {
                            val lb = layoutBoxes[blockIdx]
                            entry["blockType"] = lb.type
                            entry["blockLeft"] = lb.box.left.toDouble()
                            entry["blockTop"] = lb.box.top.toDouble()
                            entry["blockRight"] = lb.box.right.toDouble()
                            entry["blockBottom"] = lb.box.bottom.toDouble()
                        }
                    }
                    results.add(entry)
                }
            }
            return results
        } finally {
            if (bitmap != rawBitmap) {
                bitmap.recycle()
            }
            rawBitmap.recycle()
        }
    }

    // PP-DocLayout-S label list (official inference.yml, 23 classes). The
    // `number` class (page numbers) is remapped to `page_number` below so it
    // matches LayoutBlock.isSkippableNoise on the Dart side.
    private val layoutLabels = listOf(
        "paragraph_title", "image", "text", "number", "abstract", "content",
        "figure_title", "formula", "table", "table_title", "reference",
        "doc_title", "footnote", "header", "algorithm", "footer", "seal",
        "chart_title", "chart", "formula_number", "header_image",
        "footer_image", "aside_text",
    )

    private data class LayoutBox(val type: String, val box: RectF)

    private fun layoutTypeFor(clsId: Int): String = when (clsId) {
        3 -> "page_number"
        else -> layoutLabels.getOrElse(clsId) { "text" }
    }

    /**
     * Runs PP-DocLayout-S (PicoDet) on [bitmap]. Contract verified against
     * the exported layout.onnx: stretch-resize to 480x480, ImageNet
     * normalization, scale_factor = [480/H, 480/W] (height-scale first);
     * output rows are [cls_id, score, x1, y1, x2, y2] in original-image
     * pixels. Returns boxes in XY-cut reading order with normalized coords;
     * empty on any failure (layout is additive, never fatal to OCR).
     */
    private fun detectLayoutBlocks(bitmap: Bitmap): List<LayoutBox> {
        val session = layoutSession ?: return emptyList()
        val target = 480
        val resized = Bitmap.createScaledBitmap(bitmap, target, target, true)
        try {
            val pixels = IntArray(target * target)
            resized.getPixels(pixels, 0, target, 0, 0, target, target)

            val planeSize = target * target
            val arr = FloatArray(3 * planeSize)
            val inv255 = 1f / 255f
            for (i in 0 until planeSize) {
                val c = pixels[i]
                arr[i] = (((c shr 16) and 0xFF) * inv255 - 0.485f) / 0.229f
                arr[planeSize + i] = (((c shr 8) and 0xFF) * inv255 - 0.456f) / 0.224f
                arr[2 * planeSize + i] = ((c and 0xFF) * inv255 - 0.406f) / 0.225f
            }
            val inputBuf = ByteBuffer.allocateDirect(arr.size * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .apply {
                    put(arr)
                    rewind()
                }
            val scaleBuf = ByteBuffer.allocateDirect(8)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .apply {
                    put(target.toFloat() / max(1, bitmap.height))
                    put(target.toFloat() / max(1, bitmap.width))
                    rewind()
                }

            val inputNames = session.inputNames.toList()
            val imageName = inputNames.firstOrNull { it == "image" }
                ?: inputNames.firstOrNull() ?: "image"
            val scaleName = inputNames.firstOrNull { it == "scale_factor" }
                ?: inputNames.getOrNull(1) ?: imageName

            val imgTensor = OnnxTensor.createTensor(
                env,
                inputBuf,
                longArrayOf(1, 3, target.toLong(), target.toLong()),
            )
            val scaleTensor = OnnxTensor.createTensor(
                env,
                scaleBuf,
                longArrayOf(1, 2),
            )

            val boxes = mutableListOf<LayoutBox>()
            imgTensor.use { imgT ->
                scaleTensor.use { scaleT ->
                    session.run(mapOf(imageName to imgT, scaleName to scaleT)).use { outputs ->
                        val outTensor = outputs[0] as OnnxTensor
                        val fb = outTensor.floatBuffer
                        val values = FloatArray(fb.remaining())
                        fb.get(values)
                        var i = 0
                        while (i + 6 <= values.size) {
                            val clsId = values[i].roundToInt()
                            val score = values[i + 1]
                            if (score >= 0.5f && clsId in layoutLabels.indices) {
                                val left = (values[i + 2] / bitmap.width).coerceIn(0f, 1f)
                                val top = (values[i + 3] / bitmap.height).coerceIn(0f, 1f)
                                val right = (values[i + 4] / bitmap.width).coerceIn(0f, 1f)
                                val bottom = (values[i + 5] / bitmap.height).coerceIn(0f, 1f)
                                if (right > left && bottom > top) {
                                    boxes.add(
                                        LayoutBox(
                                            layoutTypeFor(clsId),
                                            RectF(left, top, right, bottom),
                                        ),
                                    )
                                }
                            }
                            i += 6
                        }
                    }
                }
            }
            val sorted = sortLayoutReadingOrder(boxes)
            Log.d("OnnxOcrEngine", "layout blocks detected: ${sorted.size}")
            return sorted
        } catch (e: Exception) {
            Log.w("OnnxOcrEngine", "Layout detection failed; continuing without layout", e)
            return emptyList()
        } finally {
            if (resized != bitmap) resized.recycle()
        }
    }

    /** XY-cut reading-order sort for layout boxes (mirrors line sorting). */
    private fun sortLayoutReadingOrder(boxes: List<LayoutBox>, depth: Int = 0): List<LayoutBox> =
        sortByXYCut(boxes, { it.box }, depth)

    /**
     * Index of the layout block owning [lineBox]: the smallest block
     * containing the line center, else the block with the greatest overlap
     * (>= 50% of the line area, smallest block on ties), else the nearest
     * block within a small center-to-rect margin (gutter fragments), else -1.
     */
    private fun assignLayoutBlock(lineBox: RectF, blocks: List<LayoutBox>): Int {
        if (blocks.isEmpty()) return -1
        val cx = (lineBox.left + lineBox.right) / 2f
        val cy = (lineBox.top + lineBox.bottom) / 2f

        var best = -1
        var bestArea = Float.MAX_VALUE
        for ((idx, block) in blocks.withIndex()) {
            val bb = block.box
            if (cx >= bb.left && cx <= bb.right && cy >= bb.top && cy <= bb.bottom) {
                val area = (bb.right - bb.left) * (bb.bottom - bb.top)
                if (area < bestArea) {
                    bestArea = area
                    best = idx
                }
            }
        }
        if (best >= 0) return best

        val lineArea = max(1e-5f, (lineBox.right - lineBox.left) * (lineBox.bottom - lineBox.top))
        var bestRatio = 0.5f
        var bestOverlapArea = Float.MAX_VALUE
        var bestOverlap = -1
        for ((idx, block) in blocks.withIndex()) {
            val bb = block.box
            val interW = max(0f, min(lineBox.right, bb.right) - max(lineBox.left, bb.left))
            val interH = max(0f, min(lineBox.bottom, bb.bottom) - max(lineBox.top, bb.top))
            val ratio = (interW * interH) / lineArea
            val area = (bb.right - bb.left) * (bb.bottom - bb.top)
            if (ratio >= bestRatio && (ratio > bestRatio || area < bestOverlapArea)) {
                bestRatio = ratio
                bestOverlapArea = area
                bestOverlap = idx
            }
        }
        if (bestOverlap >= 0) return bestOverlap

        // Nearest block by center-to-rect distance (fragments sitting just
        // outside a block edge, e.g. in the column gutter). The threshold
        // keeps genuinely outside lines (page numbers, stray marks)
        // unassigned instead of forcing them into a distant block.
        var nearest = -1
        var bestDist = 0.05f
        for ((idx, block) in blocks.withIndex()) {
            val bb = block.box
            val dx = when {
                cx < bb.left -> bb.left - cx
                cx > bb.right -> cx - bb.right
                else -> 0f
            }
            val dy = when {
                cy < bb.top -> bb.top - cy
                cy > bb.bottom -> cy - bb.bottom
                else -> 0f
            }
            val dist = hypot(dx, dy)
            if (dist < bestDist) {
                bestDist = dist
                nearest = idx
            }
        }
        return nearest
    }

    /**
     * Splits flat detected lines that span a vertical gutter between two
     * side-by-side layout blocks. The cut x is the midpoint of the widest
     * horizontal gap between vertically-overlapping block pairs; both
     * fragments must be at least 8% of page width. Curved lines, lines
     * without layout blocks, and headers/footers/title-type blocks (which
     * make poor gutter references) are left untouched.
     */
    private fun splitLinesAtLayoutGutter(
        lines: List<DetectedLine>,
        layoutBoxes: List<LayoutBox>,
    ): List<DetectedLine> {
        if (layoutBoxes.size < 2) return lines
        val gutterRefs = layoutBoxes.filter {
            val w = it.box.right - it.box.left
            w in 0.08f..0.62f
        }
        if (gutterRefs.size < 2) return lines

        var bestGap = -1f
        var bestCutX = -1f
        for (i in gutterRefs.indices) {
            for (j in gutterRefs.indices) {
                if (i == j) continue
                val a = gutterRefs[i].box
                val b = gutterRefs[j].box
                if (b.left < a.right) continue // require b strictly right of a
                val overlapT = max(a.top, b.top)
                val overlapB = min(a.bottom, b.bottom)
                if (overlapB <= overlapT) continue
                val gap = b.left - a.right
                if (gap > bestGap) {
                    bestGap = gap
                    bestCutX = (a.right + b.left) / 2f
                }
            }
        }
        if (bestCutX < 0f || bestGap < 0.005f) return lines

        val out = ArrayList<DetectedLine>(lines.size)
        for (line in lines) {
            val box = line.box
            // Split flat lines, and curved lines whose fitted curve varies
            // by less than the 4.5px (prob-map) curvature threshold across
            // the whole line: those are page-tilt artefacts, and splitting
            // them is safe because both fragments reuse the same quadratic
            // (a,b,c are in normalized u-space over the line's fit span).
            // Genuinely curved lines (book-spine warp) are left intact.
            val splittable = !line.isCurved ||
                curveVariationNorm(line) < 0.006f
            val spansGutter = splittable &&
                box.left < bestCutX - 0.08f &&
                box.right > bestCutX + 0.08f
            if (!spansGutter) {
                out.add(line)
                continue
            }
            val leftBox = RectF(box.left, box.top, bestCutX - 0.004f, box.bottom)
            val rightBox = RectF(bestCutX + 0.004f, box.top, box.right, box.bottom)
            // Fragment curve fields: keep the parent fit span (fitMinX/fitMaxX
            // and a,b,c unchanged) so each fragment dewarps along the same
            // curve; only outMinX/outMaxX shrink to the fragment extents.
            // Flat lines (a=b=0) keep their flat fit.
            out.add(
                DetectedLine(
                    box = leftBox,
                    isCurved = line.isCurved,
                    fitMinX = line.fitMinX,
                    fitMaxX = line.fitMaxX,
                    outMinX = leftBox.left,
                    outMaxX = leftBox.right,
                    a = line.a,
                    b = line.b,
                    c = line.c,
                    halfHNorm = line.halfHNorm,
                ),
            )
            out.add(
                DetectedLine(
                    box = rightBox,
                    isCurved = line.isCurved,
                    fitMinX = line.fitMinX,
                    fitMaxX = line.fitMaxX,
                    outMinX = rightBox.left,
                    outMaxX = rightBox.right,
                    a = line.a,
                    b = line.b,
                    c = line.c,
                    halfHNorm = line.halfHNorm,
                ),
            )
        }
        return out
    }

    /**
     * Vertical variation of [line]'s fitted curve y(u)=a*u^2+b*u+c over
     * u in [0,1], in normalized page-height units. Used to tell page-tilt
     * "curved" flags (tiny variation) apart from real spine warp.
     */
    private fun curveVariationNorm(line: DetectedLine): Float {
        var minY = Float.POSITIVE_INFINITY
        var maxY = Float.NEGATIVE_INFINITY
        for (s in 0..8) {
            val u = s / 8f
            val y = line.a * u * u + line.b * u + line.c
            if (y < minY) minY = y
            if (y > maxY) maxY = y
        }
        return if (maxY == Float.NEGATIVE_INFINITY) 0f else maxY - minY
    }

    private class DetectedLine(
        val box: RectF,
        val isCurved: Boolean,
        val fitMinX: Float,
        val fitMaxX: Float,
        val outMinX: Float,
        val outMaxX: Float,
        val a: Float,
        val b: Float,
        val c: Float,
        val halfHNorm: Float,
    )

    private fun buildCurvedPolygon(line: DetectedLine, steps: Int = 10): List<Double> {
        val poly = ArrayList<Double>((steps + 1) * 4)
        val fitSpan = max(1e-5f, line.fitMaxX - line.fitMinX)
        val outSpan = line.outMaxX - line.outMinX
        val padH = line.halfHNorm
        for (s in 0..steps) {
            val t = s.toFloat() / steps
            val x = (line.outMinX + t * outSpan).coerceIn(0f, 1f)
            val u = (x - line.fitMinX) / fitSpan
            val yc = line.a * u * u + line.b * u + line.c
            poly.add(x.toDouble())
            poly.add((yc - padH).coerceIn(0f, 1f).toDouble())
        }
        for (s in steps downTo 0) {
            val t = s.toFloat() / steps
            val x = (line.outMinX + t * outSpan).coerceIn(0f, 1f)
            val u = (x - line.fitMinX) / fitSpan
            val yc = line.a * u * u + line.b * u + line.c
            poly.add(x.toDouble())
            poly.add((yc + padH).coerceIn(0f, 1f).toDouble())
        }
        return poly
    }

    private fun fitCurve(xs: List<Float>, ys: List<Float>, fitMinX: Float, fitMaxX: Float): FloatArray {
        val span = max(1e-5f, fitMaxX - fitMinX)
        if (xs.size < 4) {
            val meanY = ys.average().toFloat()
            return floatArrayOf(0f, 0f, meanY)
        }
        // Solve normal equations for y(u) = a*u^2 + b*u + c, u in [0, 1].
        var s0 = 0.0
        var s1 = 0.0
        var s2 = 0.0
        var s3 = 0.0
        var s4 = 0.0
        var sy0 = 0.0
        var sy1 = 0.0
        var sy2 = 0.0
        for (i in xs.indices) {
            val u = ((xs[i] - fitMinX) / span).toDouble()
            val y = ys[i].toDouble()
            val u2 = u * u
            s0 += 1.0
            s1 += u
            s2 += u2
            s3 += u2 * u
            s4 += u2 * u2
            sy0 += y
            sy1 += u * y
            sy2 += u2 * y
        }
        // Small ridge regularization prevents singular fits on short lines.
        val m = arrayOf(
            doubleArrayOf(s4 + 1e-4, s3, s2, sy2),
            doubleArrayOf(s3, s2 + 1e-4, s1, sy1),
            doubleArrayOf(s2, s1, s0, sy0),
        )
        for (col in 0 until 3) {
            var pivot = col
            for (row in col + 1 until 3) {
                if (kotlin.math.abs(m[row][col]) > kotlin.math.abs(m[pivot][col])) pivot = row
            }
            val tmp = m[col]
            m[col] = m[pivot]
            m[pivot] = tmp
            val div = m[col][col]
            if (kotlin.math.abs(div) < 1e-9) {
                return floatArrayOf(0f, 0f, (sy0 / max(1.0, s0)).toFloat())
            }
            for (j in col until 4) m[col][j] /= div
            for (row in 0 until 3) {
                if (row != col) {
                    val factor = m[row][col]
                    for (j in col until 4) m[row][j] -= factor * m[col][j]
                }
            }
        }
        return floatArrayOf(m[0][3].toFloat(), m[1][3].toFloat(), m[2][3].toFloat())
    }

    /**
     * Recursive XY-cut reading-order sort shared by detector lines and
     * layout blocks. At each level the widest whitespace gap wins
     * (horizontal >= 0.015 normalized Y, vertical >= 0.025 normalized X).
     * Boxes spanning >60% of the width (or >25% of the height) are excluded
     * from gap accumulation so a single wide/tall box — a merged
     * cross-column line, a full-width header — cannot bridge the gutter
     * and defeat the column cut. Falls back to top-to-bottom /
     * left-to-right within each leaf block.
     */
    private fun <T> sortByXYCut(items: List<T>, boxOf: (T) -> RectF, depth: Int = 0): List<T> {
        fun fallback(list: List<T>): List<T> = list.sortedWith(
            compareBy<T> { (boxOf(it).top * 50f).roundToInt() }.thenBy { boxOf(it).left },
        )
        if (items.size <= 1 || depth > 8) return fallback(items)

        // Widest horizontal gap (split upper/lower along Y).
        val byTop = items.sortedBy { boxOf(it).top }
        var bestHGap = 0f
        var bestHSplit = -1
        var maxBottom = Float.NEGATIVE_INFINITY
        for (i in byTop.indices) {
            val b = boxOf(byTop[i])
            if (i > 0 && maxBottom != Float.NEGATIVE_INFINITY) {
                val gap = b.top - maxBottom
                if (gap > bestHGap) {
                    bestHGap = gap
                    bestHSplit = i
                }
            }
            if (b.bottom - b.top <= 0.25f) maxBottom = max(maxBottom, b.bottom)
        }

        // Widest vertical gap (split left/right along X).
        val byLeft = items.sortedBy { boxOf(it).left }
        var bestVGap = 0f
        var bestVSplit = -1
        var maxRight = Float.NEGATIVE_INFINITY
        for (i in byLeft.indices) {
            val b = boxOf(byLeft[i])
            if (i > 0 && maxRight != Float.NEGATIVE_INFINITY) {
                val gap = b.left - maxRight
                if (gap > bestVGap) {
                    bestVGap = gap
                    bestVSplit = i
                }
            }
            if (b.right - b.left <= 0.60f) maxRight = max(maxRight, b.right)
        }

        val splitH = bestHSplit > 0 && bestHGap > 0.015f
        val splitV = bestVSplit > 0 && bestVGap > 0.025f
        return when {
            splitH && (!splitV || bestHGap >= bestVGap) ->
                sortByXYCut(byTop.subList(0, bestHSplit), boxOf, depth + 1) +
                    sortByXYCut(byTop.subList(bestHSplit, byTop.size), boxOf, depth + 1)
            splitV ->
                sortByXYCut(byLeft.subList(0, bestVSplit), boxOf, depth + 1) +
                    sortByXYCut(byLeft.subList(bestVSplit, byLeft.size), boxOf, depth + 1)
            else -> fallback(items)
        }
    }

    private fun sortReadingOrderXYCut(lines: List<DetectedLine>, depth: Int = 0): List<DetectedLine> =
        sortByXYCut(lines, { it.box }, depth)

    private fun detectLines(det: OrtSession, bitmap: Bitmap, cfg: PackConfig): List<DetectedLine> {
        val srcW = bitmap.width
        val srcH = bitmap.height
        val maxSide = cfg.detMaxSide
        val scale = min(1f, maxSide.toFloat() / max(srcW, srcH).toFloat())
        val targetW = max(32, (((srcW * scale) / 32f).roundToInt()) * 32)
        val targetH = max(32, (((srcH * scale) / 32f).roundToInt()) * 32)

        val resized = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        resized.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        if (resized != bitmap) resized.recycle()

        val planeSize = targetW * targetH
        val arr = FloatArray(3 * planeSize)
        val mean0 = cfg.detMean[0]
        val mean1 = cfg.detMean[1]
        val mean2 = cfg.detMean[2]
        val invStd0 = cfg.detInvStd[0]
        val invStd1 = cfg.detInvStd[1]
        val invStd2 = cfg.detInvStd[2]
        val inv255 = 1f / 255f

        for (i in 0 until planeSize) {
            val c = pixels[i]
            arr[i] = (((c shr 16) and 0xFF) * inv255 - mean0) * invStd0
            arr[planeSize + i] = (((c shr 8) and 0xFF) * inv255 - mean1) * invStd1
            arr[2 * planeSize + i] = ((c and 0xFF) * inv255 - mean2) * invStd2
        }
        val inputBuf = ByteBuffer.allocateDirect(arr.size * 4)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
            .apply {
                put(arr)
                rewind()
            }

        val inputName = det.inputNames.first()
        val tensor = OnnxTensor.createTensor(
            env,
            inputBuf,
            longArrayOf(1, 3, targetH.toLong(), targetW.toLong()),
        )

        val probMap: FloatArray
        tensor.use { t ->
            det.run(mapOf(inputName to t)).use { outputs ->
                val outTensor = outputs[0] as OnnxTensor
                probMap = outTensor.floatBuffer.let { fb ->
                    val arr = FloatArray(fb.remaining())
                    fb.get(arr)
                    arr
                }
            }
        }

        // Connected-components extraction on thresholded probability map.
        val visited = BooleanArray(planeSize)
        val lines = mutableListOf<DetectedLine>()
        val queue = ArrayDeque<Int>()
        val compPixels = ArrayList<Int>(512)
        val threshold = 0.30f

        for (y in 0 until targetH) {
            for (x in 0 until targetW) {
                val idx = y * targetW + x
                if (visited[idx] || probMap[idx] < threshold) continue

                visited[idx] = true
                queue.clear()
                compPixels.clear()
                queue.add(idx)

                var minX = x
                var maxX = x
                var minY = y
                var maxY = y

                while (queue.isNotEmpty()) {
                    val cur = queue.removeFirst()
                    compPixels.add(cur)
                    val cx = cur % targetW
                    val cy = cur / targetW
                    if (cx < minX) minX = cx
                    if (cx > maxX) maxX = cx
                    if (cy < minY) minY = cy
                    if (cy > maxY) maxY = cy

                    val neighbors = intArrayOf(
                        if (cx > 0) cur - 1 else -1,
                        if (cx + 1 < targetW) cur + 1 else -1,
                        if (cy > 0) cur - targetW else -1,
                        if (cy + 1 < targetH) cur + targetW else -1,
                    )
                    for (n in neighbors) {
                        if (n >= 0 && !visited[n] && probMap[n] >= threshold) {
                            visited[n] = true
                            queue.add(n)
                        }
                    }
                }

                val bw = maxX - minX + 1
                val bh = maxY - minY + 1
                if (bw >= 8 && bh >= 5) {
                    val colSumY = IntArray(bw)
                    val colCount = IntArray(bw)
                    val colMinY = IntArray(bw) { Int.MAX_VALUE }
                    val colMaxY = IntArray(bw) { Int.MIN_VALUE }
                    for (p in compPixels) {
                        val cx = (p % targetW) - minX
                        val cy = p / targetW
                        colSumY[cx] += cy
                        colCount[cx]++
                        if (cy < colMinY[cx]) colMinY[cx] = cy
                        if (cy > colMaxY[cx]) colMaxY[cx] = cy
                    }

                    val xs = ArrayList<Float>(bw)
                    val ys = ArrayList<Float>(bw)
                    val heights = ArrayList<Int>(bw)
                    for (dx in 0 until bw) {
                        if (colCount[dx] > 0) {
                            xs.add((minX + dx) / targetW.toFloat())
                            ys.add((colSumY[dx].toFloat() / colCount[dx]) / targetH.toFloat())
                            heights.add(colMaxY[dx] - colMinY[dx] + 1)
                        }
                    }
                    heights.sort()
                    val p90ColH = heights[((heights.size - 1) * 9) / 10].toFloat()

                    val fitMinX = minX / targetW.toFloat()
                    val fitMaxX = maxX / targetW.toFloat()
                    val coef = fitCurve(xs, ys, fitMinX, fitMaxX)

                    // Measure vertical curve/tilt span in probMap pixels; only dewarp genuinely curved lines.
                    var minFitY = Float.POSITIVE_INFINITY
                    var maxFitY = Float.NEGATIVE_INFINITY
                    for (s in 0..8) {
                        val u = s / 8f
                        val fy = (coef[0] * u * u + coef[1] * u + coef[2]) * targetH
                        if (fy < minFitY) minFitY = fy
                        if (fy > maxFitY) maxFitY = fy
                    }
                    val isCurved = (maxFitY - minFitY) >= 4.5f

                    // DBNet predicts shrunk text-center kernels (~0.4-0.5x height); unclip around
                    // 90th-percentile column thickness so ascenders/matras/kars are never clipped,
                    // while keeping horizontal padding tight so wide lines don't include empty/dark margins.
                    val padX = ((p90ColH * 0.25f + 4f) / targetW).coerceAtMost(10f / targetW)
                    val outMinX = (fitMinX - padX).coerceIn(0f, 1f)
                    val outMaxX = (fitMaxX + padX).coerceIn(outMinX + 1e-4f, 1f)
                    val halfHNorm = ((p90ColH * 1.25f + 6f) / targetH).coerceAtLeast(5f / targetH)
                    val boxPadY = ((if (isCurved) p90ColH else bh.toFloat()) * 0.65f + 5f)

                    val box = RectF(
                        outMinX,
                        ((minY - boxPadY) / targetH).coerceIn(0f, 1f),
                        outMaxX,
                        ((maxY + boxPadY) / targetH).coerceIn(0f, 1f),
                    )
                    lines.add(
                        DetectedLine(
                            box = box,
                            isCurved = isCurved,
                            fitMinX = fitMinX,
                            fitMaxX = fitMaxX,
                            outMinX = outMinX,
                            outMaxX = outMaxX,
                            a = coef[0],
                            b = coef[1],
                            c = coef[2],
                            halfHNorm = halfHNorm,
                        ),
                    )
                }
            }
        }

        return sortReadingOrderXYCut(lines)
    }

    private class PreparedLine(
        val index: Int,
        val box: RectF,
        val targetW: Int,
        val channels: FloatArray,
    )

    private fun isBlackoutCrop(darkCount: Int, totalPixels: Int, lumaSum: Double): Boolean {
        if (totalPixels <= 0) return true
        val darkFraction = darkCount.toFloat() / totalPixels
        val meanLuma = lumaSum / totalPixels
        return darkFraction > 0.50f && meanLuma < 105.0
    }

    private fun prepareFlatLine(index: Int, box: RectF, lineBitmap: Bitmap, cfg: PackConfig): PreparedLine? {
        val targetH = cfg.recInputHeight
        val targetW = (lineBitmap.width * targetH.toFloat() / max(1, lineBitmap.height))
            .roundToInt()
            .coerceIn(16, cfg.recMaxWidth)
        val resized = Bitmap.createScaledBitmap(lineBitmap, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        resized.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        if (resized != lineBitmap) resized.recycle()

        val planeSize = targetW * targetH
        val arr = FloatArray(3 * planeSize)
        val mean0 = cfg.recMean[0]
        val mean1 = cfg.recMean[1]
        val mean2 = cfg.recMean[2]
        val invStd0 = cfg.recInvStd[0]
        val invStd1 = cfg.recInvStd[1]
        val invStd2 = cfg.recInvStd[2]
        val inv255 = 1f / 255f
        var darkCount = 0
        var lumaSum = 0.0
        for (i in pixels.indices) {
            val c = pixels[i]
            val r = (c shr 16) and 0xFF
            val g = (c shr 8) and 0xFF
            val b = c and 0xFF
            val luma = (r + g + b) / 3f
            lumaSum += luma
            if (luma < 65f) darkCount++
            arr[i] = (r * inv255 - mean0) * invStd0
            arr[planeSize + i] = (g * inv255 - mean1) * invStd1
            arr[2 * planeSize + i] = (b * inv255 - mean2) * invStd2
        }
        if (isBlackoutCrop(darkCount, planeSize, lumaSum)) return null
        return PreparedLine(index, box, targetW, arr)
    }

    private fun prepareDewarpedLine(
        index: Int,
        line: DetectedLine,
        pagePixels: IntArray,
        bmpW: Int,
        bmpH: Int,
        cfg: PackConfig,
    ): PreparedLine? {
        // Sample along the fitted curve y(u) = a*u^2 + b*u + c into a flat [3, targetH, targetW]
        // RGB tensor normalized with manifest mean/std.
        val targetH = cfg.recInputHeight
        val linePxW = ((line.outMaxX - line.outMinX) * bmpW).roundToInt().coerceAtLeast(1)
        val linePxH = (2f * line.halfHNorm * bmpH).roundToInt().coerceAtLeast(1)
        val targetW = (linePxW * targetH.toFloat() / linePxH)
            .roundToInt()
            .coerceIn(16, cfg.recMaxWidth)

        val planeSize = targetW * targetH
        val arr = FloatArray(3 * planeSize)
        val mean0 = cfg.recMean[0]
        val mean1 = cfg.recMean[1]
        val mean2 = cfg.recMean[2]
        val invStd0 = cfg.recInvStd[0]
        val invStd1 = cfg.recInvStd[1]
        val invStd2 = cfg.recInvStd[2]
        val inv255 = 1f / 255f

        val fitSpan = max(1e-5f, line.fitMaxX - line.fitMinX)
        val outSpan = line.outMaxX - line.outMinX
        val halfHPx = line.halfHNorm * (bmpH - 1)
        var darkCount = 0
        var lumaSum = 0.0

        for (ox in 0 until targetW) {
            val t = ox.toFloat() / max(1, targetW - 1)
            val xNorm = line.outMinX + t * outSpan
            val u = (xNorm - line.fitMinX) / fitSpan
            val yCenterPx = (line.a * u * u + line.b * u + line.c) * (bmpH - 1)
            val srcX = (xNorm * (bmpW - 1)).coerceIn(0f, (bmpW - 1).toFloat())
            val x0 = srcX.toInt()
            val x1 = min(x0 + 1, bmpW - 1)
            val fx = srcX - x0

            for (oy in 0 until targetH) {
                val v = (oy.toFloat() / (targetH - 1)) * 2f - 1f
                val srcY = (yCenterPx + v * halfHPx).coerceIn(0f, (bmpH - 1).toFloat())
                val y0 = srcY.toInt()
                val y1 = min(y0 + 1, bmpH - 1)
                val fy = srcY - y0

                val p00 = pagePixels[y0 * bmpW + x0]
                val p10 = pagePixels[y0 * bmpW + x1]
                val p01 = pagePixels[y1 * bmpW + x0]
                val p11 = pagePixels[y1 * bmpW + x1]

                val w00 = (1f - fx) * (1f - fy)
                val w10 = fx * (1f - fy)
                val w01 = (1f - fx) * fy
                val w11 = fx * fy

                val r = ((p00 shr 16) and 0xFF) * w00 + ((p10 shr 16) and 0xFF) * w10 +
                    ((p01 shr 16) and 0xFF) * w01 + ((p11 shr 16) and 0xFF) * w11
                val g = ((p00 shr 8) and 0xFF) * w00 + ((p10 shr 8) and 0xFF) * w10 +
                    ((p01 shr 8) and 0xFF) * w01 + ((p11 shr 8) and 0xFF) * w11
                val b = (p00 and 0xFF) * w00 + (p10 and 0xFF) * w10 +
                    (p01 and 0xFF) * w01 + (p11 and 0xFF) * w11

                val luma = (r + g + b) / 3f
                lumaSum += luma
                if (luma < 65f) darkCount++

                val dstIdx = oy * targetW + ox
                arr[dstIdx] = (r * inv255 - mean0) * invStd0
                arr[planeSize + dstIdx] = (g * inv255 - mean1) * invStd1
                arr[2 * planeSize + dstIdx] = (b * inv255 - mean2) * invStd2
            }
        }
        if (isBlackoutCrop(darkCount, planeSize, lumaSum)) return null
        return PreparedLine(index, line.box, targetW, arr)
    }

    private fun recognizeBatch(rec: OrtSession, batch: List<PreparedLine>, cfg: PackConfig): List<String> {
        val targetH = cfg.recInputHeight
        val maxW = ((batch.maxOf { it.targetW } + 3) / 4) * 4
        val batchPlane = targetH * maxW
        val batchSampleSize = 3 * batchPlane
        val padded = FloatArray(batch.size * batchSampleSize)

        for (b in batch.indices) {
            val item = batch[b]
            val srcW = item.targetW
            val srcPlane = targetH * srcW
            val dstBase = b * batchSampleSize
            for (c in 0 until 3) {
                val srcChanBase = c * srcPlane
                val dstChanBase = dstBase + c * batchPlane
                for (y in 0 until targetH) {
                    System.arraycopy(item.channels, srcChanBase + y * srcW, padded, dstChanBase + y * maxW, srcW)
                }
            }
        }

        val buf = ByteBuffer.allocateDirect(padded.size * 4)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
            .apply {
                put(padded)
                rewind()
            }

        val inputName = rec.inputNames.first()
        val tensor = OnnxTensor.createTensor(
            env,
            buf,
            longArrayOf(batch.size.toLong(), 3, targetH.toLong(), maxW.toLong()),
        )

        val out = ArrayList<String>(batch.size)
        tensor.use { t ->
            rec.run(mapOf(inputName to t)).use { outputs ->
                val outTensor = outputs[0] as OnnxTensor
                val shape = outTensor.info.shape
                val seqLen = shape[1].toInt()
                val numClasses = shape[2].toInt()
                val fb = outTensor.floatBuffer

                // PaddleOCR CTC: 0 = blank, 1..N = dictionary[idx - 1], N+1 = space.
                for (b in batch.indices) {
                    val validSteps = min(seqLen, ceil(batch[b].targetW / 4.0).toInt() + 1)
                    val batchOffset = b * seqLen * numClasses
                    val sb = StringBuilder()
                    var prevIdx = -1
                    for (tStep in 0 until validSteps) {
                        var bestIdx = 0
                        var bestVal = Float.NEGATIVE_INFINITY
                        val base = batchOffset + tStep * numClasses
                        for (c in 0 until numClasses) {
                            val v = fb.get(base + c)
                            if (v > bestVal) {
                                bestVal = v
                                bestIdx = c
                            }
                        }
                        if (bestIdx != 0 && bestIdx != prevIdx) {
                            val charIdx = bestIdx - 1
                            if (charIdx < dictionary.size) {
                                sb.append(dictionary[charIdx])
                            } else if (cfg.spaceAtEnd && charIdx == dictionary.size) {
                                sb.append(' ')
                            }
                        }
                        prevIdx = bestIdx
                    }
                    val rawText = sb.toString()
                    out.add(if (cfg.useBanglaCleanup) cleanBanglaOcrText(rawText) else rawText.trim())
                }
            }
        }
        return out
    }

    private fun cleanBanglaOcrText(raw: String): String {
        var text = raw.trim()
        if (text.isEmpty()) return ""
        // Remove stray spaces before Bangla dependent signs (kar, hasant, anusvara, visarga, chandrabindu, nukta)
        text = text.replace(Regex("\\s+([\u0981-\u0983\u09BC\u09BE-\u09CD\u09D7])"), "$1")
        // Collapse duplicate hasants or duplicate dependent vowel signs from CTC jitter
        text = text.replace(Regex("\u09CD{2,}"), "\u09CD")
        text = text.replace(Regex("([\u09BE-\u09CC])\\1+"), "$1")
        // Strip orphan hasant at the start of a line or right after whitespace
        text = text.replace(Regex("(^|\\s)\u09CD+"), "$1")
        // Tighten spaces before common punctuation
        text = text.replace(Regex("\\s+([।,.;:!?\\)\\]])"), "$1")
        return text.replace(Regex("\\s{2,}"), " ").trim()
    }

    fun close() {
        detSession?.close()
        recSession?.close()
        docOriSession?.close()
        textlineOriSession?.close()
        layoutSession?.close()
        detSession = null
        recSession = null
        docOriSession = null
        textlineOriSession = null
        layoutSession = null
        loadedDir = null
    }
}
