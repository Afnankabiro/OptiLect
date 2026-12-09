package com.optilect.optilect

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.pdf.PdfRenderer
import android.media.ExifInterface
import android.net.Uri
import android.os.ParcelFileDescriptor
import androidx.core.content.FileProvider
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
        private const val REQ_SAF_PDFS = 9043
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
            val detModelDir = call.argument<String>("detModelDir") ?: modelDir
            val layoutModelDir = call.argument<String>("layoutModelDir")
            if (imagePath == null || modelDir == null) {
                result.error("INVALID_ARGS", "Missing imagePath or modelDir", null)
                return@setMethodCallHandler
            }
            executor.execute {
                try {
                    val lines = onnxEngine.recognize(imagePath, modelDir, detModelDir, layoutModelDir)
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
            "com.optilect/app_info",
        ).setMethodCallHandler { call, result ->
            if (call.method != "getAppInfo") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            result.success(
                mapOf(
                    "versionName" to BuildConfig.VERSION_NAME,
                    "gitCommit" to BuildConfig.GIT_COMMIT,
                    "isRelease" to BuildConfig.IS_TAG_BUILD,
                ),
            )
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.optilect/saf_picker",
        ).setMethodCallHandler { call, result ->
            val (mimeType, requestCode) = when (call.method) {
                "pickImages" -> "image/*" to REQ_SAF_IMAGES
                "pickPdfs" -> "application/pdf" to REQ_SAF_PDFS
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }
            if (pendingSafResult != null) {
                result.error("BUSY", "Picker already active", null)
                return@setMethodCallHandler
            }
            pendingSafResult = result
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mimeType
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
            startActivityForResult(intent, requestCode)
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.optilect/file_share",
        ).setMethodCallHandler { call, result ->
            if (call.method != "shareFile") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")
            val mimeType = call.argument<String>("mimeType") ?: "text/plain"
            if (path.isNullOrEmpty()) {
                result.error("INVALID_ARGS", "Missing path", null)
                return@setMethodCallHandler
            }
            try {
                val source = File(path)
                require(source.exists()) { "File not found: $path" }
                // Share a copy from cacheDir, which is unambiguously covered
                // by <cache-path>. The originals live under Flutter's
                // app_flutter/ documents dir (filesDir's sibling on newer
                // Android, not a child of files/), so pointing FileProvider
                // straight at them fails with "no configured root".
                val shareDir = File(cacheDir, "shared_logs").apply { mkdirs() }
                val file = File(shareDir, source.name)
                source.inputStream().use { input ->
                    file.outputStream().use { output -> input.copyTo(output) }
                }
                val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
                val sendIntent = Intent(Intent.ACTION_SEND).apply {
                    type = mimeType
                    putExtra(Intent.EXTRA_STREAM, uri)
                    putExtra(Intent.EXTRA_SUBJECT, file.name)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                val chooser = Intent.createChooser(sendIntent, "Share log")
                chooser.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                startActivity(chooser)
                result.success(true)
            } catch (e: Exception) {
                result.error("SHARE_FAILED", e.message ?: "Unknown error", null)
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_SAF_IMAGES && requestCode != REQ_SAF_PDFS) return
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
                    if (requestCode == REQ_SAF_PDFS) {
                        paths.addAll(renderPdfUriToImages(uri))
                    } else {
                        val outFile = File(cacheDir, "saf_${UUID.randomUUID()}.jpg")
                        contentResolver.openInputStream(uri)?.use { input ->
                            FileOutputStream(outFile).use { output -> input.copyTo(output) }
                        }
                        if (outFile.exists() && outFile.length() > 0) {
                            paths.add(outFile.absolutePath)
                        }
                    }
                } catch (_: Exception) {
                    // Skip unreadable URI or corrupted PDF.
                }
            }
            runOnUiThread { result.success(paths) }
        }
    }

    private fun renderPdfUriToImages(uri: Uri): List<String> {
        val tempPdf = File(cacheDir, "saf_src_${UUID.randomUUID()}.pdf")
        val pagePaths = mutableListOf<String>()
        try {
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(tempPdf).use { output -> input.copyTo(output) }
            }
            if (!tempPdf.exists() || tempPdf.length() == 0L) {
                return pagePaths
            }
            ParcelFileDescriptor.open(tempPdf, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                val renderer = PdfRenderer(pfd)
                try {
                    val maxDim = 2000
                    for (i in 0 until renderer.pageCount) {
                        val page = renderer.openPage(i)
                        try {
                            val longest = max(page.width, page.height).coerceAtLeast(1)
                            val scale = (maxDim.toFloat() / longest.toFloat()).coerceIn(1.0f, 3.0f)
                            val width = (page.width * scale).roundToInt().coerceAtLeast(1)
                            val height = (page.height * scale).roundToInt().coerceAtLeast(1)

                            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                            try {
                                bitmap.eraseColor(Color.WHITE)
                                page.render(
                                    bitmap,
                                    null,
                                    null,
                                    PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY,
                                )
                                val outFile = File(cacheDir, "saf_pdf_${UUID.randomUUID()}.jpg")
                                FileOutputStream(outFile).use { out ->
                                    bitmap.compress(Bitmap.CompressFormat.JPEG, 92, out)
                                }
                                if (outFile.exists() && outFile.length() > 0L) {
                                    pagePaths.add(outFile.absolutePath)
                                }
                            } finally {
                                bitmap.recycle()
                            }
                        } finally {
                            page.close()
                        }
                    }
                } finally {
                    renderer.close()
                }
            }
        } finally {
            tempPdf.delete()
        }
        return pagePaths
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

        val outPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

        outCanvas.drawBitmap(bitmap, warp, outPaint)
        bitmap.recycle()

        // 3. CamScanner-style Magic Grayscale: illumination normalization + contrast stretch.
        applyMagicGrayscaleEnhance(outBitmap)

        FileOutputStream(outputPath).use { out ->
            outBitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        }
        outBitmap.recycle()
    }

    private fun applyMagicGrayscaleEnhance(bitmap: Bitmap) {
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) return

        val bgBitmap = estimatePaperLumaBackground(bitmap)
        val n = w * h
        val pixels = IntArray(n)
        val bgPixels = IntArray(n)
        bitmap.getPixels(pixels, 0, w, 0, 0, w, h)
        bgBitmap.getPixels(bgPixels, 0, w, 0, 0, w, h)
        bgBitmap.recycle()

        // Normalize luminance against local paper illumination, snap near-white paper to 255,
        // and boost ink contrast in crisp grayscale.
        val low = 24f
        val span = 206f // [24..230] -> [0..255]
        for (i in 0 until n) {
            val c = pixels[i]
            val r = (c shr 16) and 0xFF
            val g = (c shr 8) and 0xFF
            val b = c and 0xFF
            val luma = (30 * r + 59 * g + 11 * b) / 100f
            val bgLuma = max(40, bgPixels[i] and 0xFF).toFloat()

            val v = (((luma * 255f / bgLuma) - low) * (255f / span))
                .roundToInt()
                .coerceIn(0, 255)
            pixels[i] = (0xFF shl 24) or (v shl 16) or (v shl 8) or v
        }
        bitmap.setPixels(pixels, 0, w, 0, 0, w, h)
    }

    private fun estimatePaperLumaBackground(src: Bitmap): Bitmap {
        val w = src.width
        val h = src.height
        val scale = 120f / max(w, h).toFloat()
        val sw = max(8, (w * scale).roundToInt())
        val sh = max(8, (h * scale).roundToInt())

        val small = Bitmap.createScaledBitmap(src, sw, sh, true)
        val raw = IntArray(sw * sh)
        small.getPixels(raw, 0, sw, 0, 0, sw, sh)
        val luma = IntArray(sw * sh) { idx ->
            val p = raw[idx]
            val r = (p shr 16) and 0xFF
            val g = (p shr 8) and 0xFF
            val b = p and 0xFF
            (30 * r + 59 * g + 11 * b) / 100
        }

        // 5x5 morphological max filter removes text strokes, leaving local paper illumination.
        val dilated = IntArray(sw * sh)
        for (y in 0 until sh) {
            val y0 = max(0, y - 2)
            val y1 = min(sh - 1, y + 2)
            for (x in 0 until sw) {
                val x0 = max(0, x - 2)
                val x1 = min(sw - 1, x + 2)
                var maxL = 0
                for (yy in y0..y1) {
                    val row = yy * sw
                    for (xx in x0..x1) {
                        val v = luma[row + xx]
                        if (v > maxL) maxL = v
                    }
                }
                dilated[y * sw + x] = maxL
            }
        }

        // 5x5 box blur smooths local paper illumination before bilinear upsampling.
        val smoothed = IntArray(sw * sh)
        for (y in 0 until sh) {
            val y0 = max(0, y - 2)
            val y1 = min(sh - 1, y + 2)
            for (x in 0 until sw) {
                val x0 = max(0, x - 2)
                val x1 = min(sw - 1, x + 2)
                var sumL = 0
                var cnt = 0
                for (yy in y0..y1) {
                    val row = yy * sw
                    for (xx in x0..x1) {
                        sumL += dilated[row + xx]
                        cnt++
                    }
                }
                val v = sumL / cnt
                smoothed[y * sw + x] = (0xFF shl 24) or (v shl 16) or (v shl 8) or v
            }
        }

        small.setPixels(smoothed, 0, sw, 0, 0, sw, sh)
        val upsampled = Bitmap.createScaledBitmap(small, w, h, true)
        if (upsampled != small) small.recycle()
        return upsampled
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
