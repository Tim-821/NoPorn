package com.bulldog.guard

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Rect
import android.util.Log
import org.tensorflow.lite.Interpreter
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel

/**
 * 纯离线本地 AI 视觉鉴黄引擎（基于 Yahoo OpenNSFW ResNet-50 TFLite）
 * - 零网络请求、零云端上传、100% 手机本地推理
 * - 内存映射加载（零额外堆内存拷贝），复用缓冲区（零 GC 抖动）
 * - 预处理：裁剪状态栏/导航栏 -> 224x224 -> BGR 通道减去 ImageNet 均值 [104, 117, 123]
 */
class NsfwClassifier(context: Context) {

    companion object {
        private const val TAG = "BulldogGuardAI"
        private const val MODEL_ASSET = "nsfw.tflite"
        private const val INPUT_SIZE = 224
        private const val MEAN_B = 104.0f
        private const val MEAN_G = 117.0f
        private const val MEAN_R = 123.0f
    }

    private val interpreter: Interpreter
    private val inputBuffer: ByteBuffer = ByteBuffer
        .allocateDirect(4 * INPUT_SIZE * INPUT_SIZE * 3)
        .order(ByteOrder.nativeOrder())
    private val pixels = IntArray(INPUT_SIZE * INPUT_SIZE)
    private val output = Array(1) { FloatArray(2) }
    private var closed = false

    init {
        val modelBuffer = loadModelFile(context)
        val options = Interpreter.Options().apply {
            setNumThreads(2)
        }
        interpreter = Interpreter(modelBuffer, options)
        val inTensor = interpreter.getInputTensor(0)
        val outTensor = interpreter.getOutputTensor(0)
        Log.i(
            TAG,
            "MODEL_LOADED_OK in=${inTensor.shape().contentToString()} ${inTensor.dataType()} out=${outTensor.shape().contentToString()}"
        )
    }

    private fun loadModelFile(context: Context): MappedByteBuffer {
        context.assets.openFd(MODEL_ASSET).use { fd ->
            FileInputStream(fd.fileDescriptor).use { fis ->
                return fis.channel.map(
                    FileChannel.MapMode.READ_ONLY,
                    fd.startOffset,
                    fd.declaredLength
                )
            }
        }
    }

    @Synchronized
    fun classify(screenshot: Bitmap): Float {
        val w = screenshot.width
        val h = screenshot.height
        if (w <= 0 || h <= 0) return 0f
        // 默认裁掉顶部状态栏(6%)和底部导航条(8%)，聚焦主内容画面
        val topCrop = (h * 0.06f).toInt().coerceIn(0, h / 4)
        val cropHeight = (h * 0.86f).toInt().coerceIn(1, h - topCrop)
        return classifyRegion(screenshot, Rect(0, topCrop, w, topCrop + cropHeight))
    }

    /**
     * 对截屏中的指定矩形区域（应用真实窗口、动态视频区域或中心缩放区域）进行裁剪放大到 224x224 推理。
     */
    @Synchronized
    fun classifyRegion(screenshot: Bitmap, region: Rect): Float {
        if (closed) return 0f

        val w = screenshot.width
        val h = screenshot.height
        if (w <= 0 || h <= 0) return 0f

        val left = region.left.coerceIn(0, w - 1)
        val top = region.top.coerceIn(0, h - 1)
        val right = region.right.coerceIn(left + 1, w)
        val bottom = region.bottom.coerceIn(top + 1, h)
        val cropW = right - left
        val cropH = bottom - top
        if (cropW < 16 || cropH < 16) return 0f

        var cropped: Bitmap? = null
        var scaled: Bitmap? = null
        try {
            cropped = if (left == 0 && top == 0 && cropW == w && cropH == h) {
                screenshot
            } else {
                Bitmap.createBitmap(screenshot, left, top, cropW, cropH)
            }
            scaled = Bitmap.createScaledBitmap(cropped, INPUT_SIZE, INPUT_SIZE, true)
            scaled.getPixels(pixels, 0, INPUT_SIZE, 0, 0, INPUT_SIZE, INPUT_SIZE)

            inputBuffer.rewind()
            for (pixel in pixels) {
                val r = ((pixel shr 16) and 0xFF).toFloat()
                val g = ((pixel shr 8) and 0xFF).toFloat()
                val b = (pixel and 0xFF).toFloat()
                // Yahoo OpenNSFW 使用 Caffe BGR 顺序
                inputBuffer.putFloat(b - MEAN_B)
                inputBuffer.putFloat(g - MEAN_G)
                inputBuffer.putFloat(r - MEAN_R)
            }

            output[0][0] = 0f
            output[0][1] = 0f
            interpreter.run(inputBuffer, output)
            return output[0][1].coerceIn(0f, 1f)
        } finally {
            if (scaled != null && scaled !== cropped && !scaled.isRecycled) {
                scaled.recycle()
            }
            if (cropped != null && cropped !== screenshot && !cropped.isRecycled) {
                cropped.recycle()
            }
        }
    }

    @Synchronized
    fun close() {
        if (!closed) {
            closed = true
            interpreter.close()
        }
    }
}
