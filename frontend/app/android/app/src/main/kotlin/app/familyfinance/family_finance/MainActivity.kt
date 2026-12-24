package app.familyfinance.family_finance

import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var onDeviceAi: OnDeviceAi? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Balances stay out of the recent-apps preview, screenshots and screen
        // recordings. Remove this line to allow screenshots again.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        onDeviceAi = OnDeviceAi(flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onDestroy() {
        onDeviceAi?.close()
        onDeviceAi = null
        super.onDestroy()
    }
}
