package app.familyfinance.family_finance

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var onDeviceAi: OnDeviceAi? = null
    private var snapshotCrypto: SnapshotCrypto? = null
    private var fingerprint: Fingerprint? = null
    private var paymentReminders: PaymentReminders? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        CrashNotes.install(applicationContext)
        super.onCreate(savedInstanceState)
        // Balances stay out of the recent-apps preview, screenshots and screen
        // recordings. Remove this line to allow screenshots again.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        onDeviceAi = OnDeviceAi(flutterEngine.dartExecutor.binaryMessenger)
        CrashNotes(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        snapshotCrypto = SnapshotCrypto(flutterEngine.dartExecutor.binaryMessenger)
        fingerprint = Fingerprint(this, flutterEngine.dartExecutor.binaryMessenger)
        paymentReminders = PaymentReminders(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "family_finance/share")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "text" -> result.success(shareText(call.argument<String>("text") ?: ""))
                    "open" -> result.success(openLink(call.argument<String>("url") ?: ""))
                    else -> result.notImplemented()
                }
            }
    }

    /** Opens the phone's share menu. False when it could not be opened. */
    private fun shareText(text: String): Boolean {
        val send = Intent(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, text)
        return try {
            startActivity(Intent.createChooser(send, null))
            true
        } catch (_: Exception) {
            false
        }
    }

    /** Opens a web address in the browser. Only secure ones. */
    private fun openLink(url: String): Boolean {
        if (!url.startsWith("https://")) return false
        return try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        paymentReminders?.answered(requestCode)
    }

    override fun onDestroy() {
        fingerprint?.close()
        fingerprint = null
        paymentReminders?.close()
        paymentReminders = null
        onDeviceAi?.close()
        onDeviceAi = null
        snapshotCrypto?.close()
        snapshotCrypto = null
        super.onDestroy()
    }
}
