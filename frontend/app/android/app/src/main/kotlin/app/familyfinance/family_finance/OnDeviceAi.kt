package app.familyfinance.family_finance

import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Google's on-device model (Gemini Nano, through ML Kit's Prompt API), for
 * phones that have it. Nothing leaves the phone. On phones without it every
 * call answers "unavailable" or null, and the app carries on without it.
 */
class OnDeviceAi(messenger: BinaryMessenger) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var model: GenerativeModel? = null
    private var downloading = false

    init {
        MethodChannel(messenger, "family_finance/on_device_ai").setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> run(result) { status() }
                "download" -> {
                    startDownload()
                    result.success(null)
                }
                "generate" -> {
                    val prompt = call.argument<String>("prompt") ?: ""
                    run(result) { generate(prompt) }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun client(): GenerativeModel = model ?: Generation.getClient().also { model = it }

    private suspend fun status(): String {
        val status = client().checkStatus()
        return when (status) {
            FeatureStatus.AVAILABLE -> "available"
            FeatureStatus.DOWNLOADABLE -> "downloadable"
            FeatureStatus.DOWNLOADING -> "downloading"
            else -> "unavailable"
        }
    }

    private fun startDownload() {
        if (downloading) return
        downloading = true
        scope.launch {
            try {
                client().download().collect { }
            } catch (_: Throwable) {
            } finally {
                downloading = false
            }
        }
    }

    private suspend fun generate(prompt: String): String? {
        if (prompt.isBlank()) return null
        val response = client().generateContent(
            generateContentRequest(TextPart(prompt)) {
                temperature = 0.1f
                topK = 1
                candidateCount = 1
            },
        )
        return response.candidates.firstOrNull()?.text
    }

    /** Runs [block] off the main thread and answers on it; any failure is null. */
    private fun run(result: MethodChannel.Result, block: suspend () -> Any?) {
        scope.launch {
            val value = try {
                block()
            } catch (_: Throwable) {
                null
            }
            withContext(Dispatchers.Main) { result.success(value) }
        }
    }

    fun close() {
        try {
            model?.close()
        } catch (_: Throwable) {
        }
        model = null
        scope.cancel()
    }
}
