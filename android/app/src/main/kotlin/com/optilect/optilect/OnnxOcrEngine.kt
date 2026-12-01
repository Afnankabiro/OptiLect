package com.optilect.optilect

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.RectF
import java.io.File
import java.nio.FloatBuffer
import java.util.ArrayDeque
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Runs offline DBNet text-line detection + CRNN recognition via ONNX Runtime
 * with Android NNAPI (GPU/NPU) acceleration when available.
 */
class OnnxOcrEngine {
    private val env: OrtEnvironment = OrtEnvironment.getEnvironment()
    private var detSession: OrtSession? = null
    private var recSession: OrtSession? = null
    private var dictionary: List<String> = emptyList()
    private var loadedDir: String? = null

    private fun ensureLoaded(modelDir: String) {
        if (loadedDir == modelDir && detSession != null && recSession != null) {
            return
        }
        close()

        val detFile = File(modelDir, "det.onnx")
        val recFile = File(modelDir, "rec.onnx")
        val dictFile = File(modelDir, "bn_dict.txt")
        require(detFile.exists() && recFile.exists() && dictFile.exists()) {
            "Missing ONNX model files in $modelDir"
        }

        val opts = OrtSession.SessionOptions().apply {
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            try {
                addNnapi()
            } catch (_: Exception) {
                // Fall back to CPU execution if NNAPI is unavailable.
            }
        }

        detSession = env.createSession(detFile.absolutePath, opts)
        recSession = env.createSession(recFile.absolutePath, opts)
        dictionary = dictFile.readLines(Charsets.UTF_8)
        loadedDir = modelDir
    }

    fun recognize(imagePath: String, modelDir: String): List<Map<String, Any>> {
        ensureLoaded(modelDir)
        val det = detSession!!
        val rec = recSession!!

        val bitmap = BitmapFactory.decodeFile(imagePath)
            ?: throw IllegalStateException("Unable to decode image: $imagePath")

        try {
            val lineBoxes = detectLines(det, bitmap)
            if (lineBoxes.isEmpty()) return emptyList()

            val results = mutableListOf<Map<String, Any>>()
            val w = bitmap.width.toFloat()
            val h = bitmap.height.toFloat()

            for (box in lineBoxes) {
                val left = (box.left * w).roundToInt().coerceIn(0, bitmap.width - 1)
                val top = (box.top * h).roundToInt().coerceIn(0, bitmap.height - 1)
                val right = (box.right * w).roundToInt().coerceIn(left + 1, bitmap.width)
                val bottom = (box.bottom * h).roundToInt().coerceIn(top + 1, bitmap.height)

                val crop = Bitmap.createBitmap(bitmap, left, top, right - left, bottom - top)
                val text = try {
                    recognizeLine(rec, crop)
                } finally {
                    crop.recycle()
                }

                if (text.isNotBlank()) {
                    results.add(
                        mapOf(
                            "text" to text,
                            "left" to box.left.toDouble(),
                            "top" to box.top.toDouble(),
                            "right" to box.right.toDouble(),
                            "bottom" to box.bottom.toDouble(),
                        ),
                    )
                }
            }
            return results
        } finally {
            bitmap.recycle()
        }
    }

    private fun detectLines(det: OrtSession, bitmap: Bitmap): List<RectF> {
        val srcW = bitmap.width
        val srcH = bitmap.height
        val maxSide = 1280
        val scale = min(1f, maxSide.toFloat() / max(srcW, srcH).toFloat())
        val targetW = max(32, (((srcW * scale) / 32f).roundToInt()) * 32)
        val targetH = max(32, (((srcH * scale) / 32f).roundToInt()) * 32)

        val resized = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        resized.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        if (resized != bitmap) resized.recycle()

        val planeSize = targetW * targetH
        val inputBuf = FloatBuffer.allocate(3 * planeSize)
        val mean = floatArrayOf(0.485f, 0.456f, 0.406f)
        val std = floatArrayOf(0.229f, 0.224f, 0.225f)

        for (i in 0 until planeSize) {
            val c = pixels[i]
            inputBuf.put(i, ((Color.red(c) / 255f) - mean[0]) / std[0])
            inputBuf.put(planeSize + i, ((Color.green(c) / 255f) - mean[1]) / std[1])
            inputBuf.put(2 * planeSize + i, ((Color.blue(c) / 255f) - mean[2]) / std[2])
        }
        inputBuf.rewind()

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
        val boxes = mutableListOf<RectF>()
        val queue = ArrayDeque<Int>()
        val threshold = 0.30f

        for (y in 0 until targetH) {
            for (x in 0 until targetW) {
                val idx = y * targetW + x
                if (visited[idx] || probMap[idx] < threshold) continue

                visited[idx] = true
                queue.clear()
                queue.add(idx)

                var minX = x
                var maxX = x
                var minY = y
                var maxY = y

                while (queue.isNotEmpty()) {
                    val cur = queue.removeFirst()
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
                    // DBNet predicts shrunk text-center kernels (~0.4-0.5x height); unclip vertically
                    // so Bangla matra (top) and kar/hasant (bottom) are not clipped.
                    val padX = (bw * 0.04f + 6f)
                    val padY = (bh * 0.60f + 4f)
                    boxes.add(
                        RectF(
                            ((minX - padX) / targetW).coerceIn(0f, 1f),
                            ((minY - padY) / targetH).coerceIn(0f, 1f),
                            ((maxX + padX) / targetW).coerceIn(0f, 1f),
                            ((maxY + padY) / targetH).coerceIn(0f, 1f),
                        ),
                    )
                }
            }
        }

        boxes.sortWith(compareBy<RectF> { (it.top * 50f).roundToInt() }.thenBy { it.left })
        return boxes
    }

    private fun recognizeLine(rec: OrtSession, lineBitmap: Bitmap): String {
        // PaddleOCR PP-OCRv4 rec input: [1, 3, 48, W] BGR normalized to [-1, 1].
        val targetH = 48
        val targetW = (lineBitmap.width * targetH.toFloat() / max(1, lineBitmap.height))
            .roundToInt()
            .coerceIn(32, 1024)
        val resized = Bitmap.createScaledBitmap(lineBitmap, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        resized.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        if (resized != lineBitmap) resized.recycle()

        val planeSize = targetW * targetH
        val buf = FloatBuffer.allocate(3 * planeSize)
        for (i in pixels.indices) {
            val c = pixels[i]
            buf.put(i, ((Color.blue(c) / 255f) - 0.5f) / 0.5f)
            buf.put(planeSize + i, ((Color.green(c) / 255f) - 0.5f) / 0.5f)
            buf.put(2 * planeSize + i, ((Color.red(c) / 255f) - 0.5f) / 0.5f)
        }
        buf.rewind()

        val inputName = rec.inputNames.first()
        val tensor = OnnxTensor.createTensor(
            env,
            buf,
            longArrayOf(1, 3, targetH.toLong(), targetW.toLong()),
        )

        tensor.use { t ->
            rec.run(mapOf(inputName to t)).use { outputs ->
                val outTensor = outputs[0] as OnnxTensor
                val shape = outTensor.info.shape
                val seqLen = shape[1].toInt()
                val numClasses = shape[2].toInt()
                val fb = outTensor.floatBuffer

                // PaddleOCR CTC: 0 = blank, 1..N = dictionary[idx - 1], N+1 = space.
                val sb = StringBuilder()
                var prevIdx = -1
                for (tStep in 0 until seqLen) {
                    var bestIdx = 0
                    var bestVal = Float.NEGATIVE_INFINITY
                    val base = tStep * numClasses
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
                        } else if (charIdx == dictionary.size) {
                            sb.append(' ')
                        }
                    }
                    prevIdx = bestIdx
                }
                return cleanBanglaOcrText(sb.toString())
            }
        }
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
        detSession = null
        recSession = null
        loadedDir = null
    }
}
