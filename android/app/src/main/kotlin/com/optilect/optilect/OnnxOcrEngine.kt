package com.optilect.optilect

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.RectF
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.ArrayDeque
import kotlin.math.ceil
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

        val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 6)
        val recOpts = OrtSession.SessionOptions().apply {
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            setIntraOpNumThreads(threads)
            setInterOpNumThreads(1)
            try {
                addXnnpack(mapOf("intra_op_num_threads" to threads.toString()))
            } catch (_: Exception) {
                // Fall back to default CPU execution if XNNPACK is unavailable.
            }
        }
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
        dictionary = dictFile.readLines(Charsets.UTF_8).filter { it.isNotEmpty() }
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

            val w = bitmap.width.toFloat()
            val h = bitmap.height.toFloat()
            val prepared = ArrayList<PreparedLine>(lineBoxes.size)

            for ((idx, box) in lineBoxes.withIndex()) {
                val left = (box.left * w).roundToInt().coerceIn(0, bitmap.width - 1)
                val top = (box.top * h).roundToInt().coerceIn(0, bitmap.height - 1)
                val right = (box.right * w).roundToInt().coerceIn(left + 1, bitmap.width)
                val bottom = (box.bottom * h).roundToInt().coerceIn(top + 1, bitmap.height)

                val crop = Bitmap.createBitmap(bitmap, left, top, right - left, bottom - top)
                try {
                    prepared.add(prepareLine(idx, box, crop))
                } finally {
                    crop.recycle()
                }
            }

            // Sort by width so batched lines share similar lengths with minimal zero-padding.
            val decoded = arrayOfNulls<String>(prepared.size)
            val byWidth = prepared.sortedBy { it.targetW }
            val batchSize = 4
            for (start in byWidth.indices step batchSize) {
                val batch = byWidth.subList(start, min(start + batchSize, byWidth.size))
                val texts = recognizeBatch(rec, batch)
                for (i in batch.indices) {
                    decoded[batch[i].index] = texts[i]
                }
            }

            val results = mutableListOf<Map<String, Any>>()
            for (i in lineBoxes.indices) {
                val text = decoded[i].orEmpty()
                if (text.isNotBlank()) {
                    val box = lineBoxes[i]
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
        val arr = FloatArray(3 * planeSize)
        val mean0 = 0.485f
        val mean1 = 0.456f
        val mean2 = 0.406f
        val invStd0 = 1f / 0.229f
        val invStd1 = 1f / 0.224f
        val invStd2 = 1f / 0.225f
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

    private class PreparedLine(
        val index: Int,
        val box: RectF,
        val targetW: Int,
        val channels: FloatArray,
    )

    private fun prepareLine(index: Int, box: RectF, lineBitmap: Bitmap): PreparedLine {
        // BanglaCRNNv2 rec input: [B, 3, 64, W] RGB normalized with ImageNet mean/std.
        val targetH = 64
        val targetW = (lineBitmap.width * targetH.toFloat() / max(1, lineBitmap.height))
            .roundToInt()
            .coerceIn(16, 1024)
        val resized = Bitmap.createScaledBitmap(lineBitmap, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        resized.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        if (resized != lineBitmap) resized.recycle()

        val planeSize = targetW * targetH
        val arr = FloatArray(3 * planeSize)
        val mean0 = 0.485f
        val mean1 = 0.456f
        val mean2 = 0.406f
        val invStd0 = 1f / 0.229f
        val invStd1 = 1f / 0.224f
        val invStd2 = 1f / 0.225f
        val inv255 = 1f / 255f
        for (i in pixels.indices) {
            val c = pixels[i]
            arr[i] = (((c shr 16) and 0xFF) * inv255 - mean0) * invStd0
            arr[planeSize + i] = (((c shr 8) and 0xFF) * inv255 - mean1) * invStd1
            arr[2 * planeSize + i] = ((c and 0xFF) * inv255 - mean2) * invStd2
        }
        return PreparedLine(index, box, targetW, arr)
    }

    private fun recognizeBatch(rec: OrtSession, batch: List<PreparedLine>): List<String> {
        val targetH = 64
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
                            } else if (charIdx == dictionary.size) {
                                sb.append(' ')
                            }
                        }
                        prevIdx = bestIdx
                    }
                    out.add(cleanBanglaOcrText(sb.toString()))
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
        detSession = null
        recSession = null
        loadedDir = null
    }
}
