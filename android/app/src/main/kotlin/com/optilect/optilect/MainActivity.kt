package com.optilect.optilect

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.media.ExifInterface
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.Executors
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQ_SAF_IMAGES = 9042
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val onnxEngine = OnnxOcrEngine()
    private var pendingSafResult: MethodChannel.Result? = null

    override fun onDestroy() {
        onnxEngine.close()
        executor.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.optilect/onnx_ocr",
        ).setMethodCallHandler { call, result ->
            if (call.method != "recognize") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val imagePath = call.argument<String>("imagePath")
            val modelDir = call.argument<String>("modelDir")
            if (imagePath == null || modelDir == null) {
                result.error("INVALID_ARGS", "Missing imagePath or modelDir", null)
                return@setMethodCallHandler
            }
            executor.execute {
                try {
                    val lines = onnxEngine.recognize(imagePath, modelDir)
                    runOnUiThread { result.success(lines) }
                } catch (e: Exception) {
                    runOnUiThread {
                        result.error("ONNX_OCR_FAILED", e.message ?: "Unknown error", null)
                    }
                }
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.optilect/image_processor",
        ).setMethodCallHandler { call, result ->
            if (call.method != "processPage") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val originalPath = call.argument<String>("originalPath")
            val outputPath = call.argument<String>("outputPath")
            val quad = call.argument<Map<String, Any>>("cropQuad")
            val blackouts = call.argument<List<Map<String, Any>>>("blackouts") ?: emptyList()
            val maxDim = call.argument<Int>("maxDimension") ?: 1400

            if (originalPath == null || outputPath == null || quad == null) {
                result.error("INVALID_ARGS", "Missing required arguments", null)
                return@setMethodCallHandler
            }

            executor.execute {
                try {
                    processImageNative(originalPath, outputPath, quad, blackouts, maxDim)
                    runOnUiThread { result.success(outputPath) }
                } catch (e: Exception) {
                    runOnUiThread {
                        result.error("PROCESS_FAILED", e.message ?: "Unknown error", null)
                    }
                }
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.optilect/saf_picker",
        ).setMethodCallHandler { call, result ->
            if (call.method != "pickImages") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pendingSafResult != null) {
                result.error("BUSY", "Picker already active", null)
                return@setMethodCallHandler
            }
            pendingSafResult = result
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
            startActivityForResult(intent, REQ_SAF_IMAGES)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_SAF_IMAGES) return
        val result = pendingSafResult ?: return
        pendingSafResult = null

        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(emptyList<String>())
            return
        }

        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        } ?: data.data?.let { uris.add(it) }

        if (uris.isEmpty()) {
            result.success(emptyList<String>())
            return
        }

        executor.execute {
            val paths = mutableListOf<String>()
            for (uri in uris) {
                try {
                    val outFile = File(cacheDir, "saf_${UUID.randomUUID()}.jpg")
                    contentResolver.openInputStream(uri)?.use { input ->
                        FileOutputStream(outFile).use { output -> input.copyTo(output) }
                    }
                    if (outFile.exists() && outFile.length() > 0) {
                        paths.add(outFile.absolutePath)
                    }
                } catch (_: Exception) {
                    // Skip unreadable URI.
                }
            }
            runOnUiThread { result.success(paths) }
        }
    }

    private fun processImageNative(
        originalPath: String,
        outputPath: String,
        quad: Map<String, Any>,
        blackouts: List<Map<String, Any>>,
        maxDim: Int,
    ) {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(originalPath, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0) {
            throw IllegalStateException("Unable to decode image bounds: $originalPath")
        }

        // Subsample huge sensor images during decode so we don't allocate 48MP bitmaps.
        var sampleSize = 1
        while (max(rawW / sampleSize, rawH / sampleSize) > maxDim * 2) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inMutable = true
        }
        var bitmap = BitmapFactory.decodeFile(originalPath, decodeOpts)
            ?: throw IllegalStateException("Unable to decode bitmap: $originalPath")

        bitmap = applyExifOrientation(originalPath, bitmap)
        if (!bitmap.isMutable) {
            val copy = bitmap.copy(Bitmap.Config.ARGB_8888, true)
            bitmap.recycle()
            bitmap = copy
        }

        val w = bitmap.width.toFloat()
        val h = bitmap.height.toFloat()

        // 1. Burn blackout strokes onto the bitmap.
        if (blackouts.isNotEmpty()) {
            val canvas = Canvas(bitmap)
            val minSide = min(w, h)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.BLACK
                style = Paint.Style.STROKE
                strokeCap = Paint.Cap.ROUND
                strokeJoin = Paint.Join.ROUND
            }
            val dotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.BLACK
                style = Paint.Style.FILL
            }

            for (stroke in blackouts) {
                @Suppress("UNCHECKED_CAST")
                val points = stroke["points"] as? List<Map<String, Any>> ?: continue
                if (points.isEmpty()) continue
                val widthRatio = (stroke["strokeWidth"] as? Number)?.toFloat() ?: 0.04f
                val strokePx = max(4f, widthRatio * minSide)
                paint.strokeWidth = strokePx

                if (points.size == 1) {
                    val x = ((points[0]["x"] as Number).toFloat() * w).coerceIn(0f, w)
                    val y = ((points[0]["y"] as Number).toFloat() * h).coerceIn(0f, h)
                    canvas.drawCircle(x, y, strokePx / 2f, dotPaint)
                } else {
                    val path = Path()
                    val x0 = ((points[0]["x"] as Number).toFloat() * w).coerceIn(0f, w)
                    val y0 = ((points[0]["y"] as Number).toFloat() * h).coerceIn(0f, h)
                    path.moveTo(x0, y0)
                    for (i in 1 until points.size) {
                        val xi = ((points[i]["x"] as Number).toFloat() * w).coerceIn(0f, w)
                        val yi = ((points[i]["y"] as Number).toFloat() * h).coerceIn(0f, h)
                        path.lineTo(xi, yi)
                    }
                    canvas.drawPath(path, paint)
                }
            }
        }

        // 2. Perspective-warp 4-point quad into a capped-resolution grayscale bitmap.
        fun pt(key: String): Pair<Float, Float> {
            @Suppress("UNCHECKED_CAST")
            val m = quad[key] as Map<String, Any>
            val x = ((m["x"] as Number).toFloat() * w).coerceIn(0f, w)
            val y = ((m["y"] as Number).toFloat() * h).coerceIn(0f, h)
            return x to y
        }

        val (tlX, tlY) = pt("topLeft")
        val (trX, trY) = pt("topRight")
        val (brX, brY) = pt("bottomRight")
        val (blX, blY) = pt("bottomLeft")

        val topW = hypot((trX - tlX).toDouble(), (trY - tlY).toDouble())
        val botW = hypot((brX - blX).toDouble(), (brY - blY).toDouble())
        val leftH = hypot((blX - tlX).toDouble(), (blY - tlY).toDouble())
        val rightH = hypot((brX - trX).toDouble(), (brY - trY).toDouble())

        var outW = max(topW, botW).roundToInt().coerceIn(1, w.roundToInt())
        var outH = max(leftH, rightH).roundToInt().coerceIn(1, h.roundToInt())
        val longest = max(outW, outH)
        if (longest > maxDim) {
            val scale = maxDim.toFloat() / longest.toFloat()
            outW = max(1, (outW * scale).roundToInt())
            outH = max(1, (outH * scale).roundToInt())
        }

        val outBitmap = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
        val outCanvas = Canvas(outBitmap)

        val warp = Matrix()
        val src = floatArrayOf(tlX, tlY, trX, trY, brX, brY, blX, blY)
        val dst = floatArrayOf(
            0f, 0f,
            outW.toFloat(), 0f,
            outW.toFloat(), outH.toFloat(),
            0f, outH.toFloat(),
        )
        warp.setPolyToPoly(src, 0, dst, 0, 4)

        // Grayscale + contrast boost in one native pass.
        val grayMatrix = ColorMatrix().apply { setSaturation(0f) }
        val contrast = 1.2f
        val translate = (-0.5f * contrast + 0.5f) * 255f
        val contrastMatrix = ColorMatrix(
            floatArrayOf(
                contrast, 0f, 0f, 0f, translate,
                0f, contrast, 0f, 0f, translate,
                0f, 0f, contrast, 0f, translate,
                0f, 0f, 0f, 1f, 0f,
            ),
        )
        grayMatrix.postConcat(contrastMatrix)

        val outPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
            colorFilter = ColorMatrixColorFilter(grayMatrix)
        }

        outCanvas.drawBitmap(bitmap, warp, outPaint)
        bitmap.recycle()

        FileOutputStream(outputPath).use { out ->
            outBitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        }
        outBitmap.recycle()
    }

    private fun applyExifOrientation(path: String, bitmap: Bitmap): Bitmap {
        val orientation = try {
            ExifInterface(path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }

        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            else -> return bitmap
        }

        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (rotated != bitmap) {
            bitmap.recycle()
        }
        return rotated
    }
}
