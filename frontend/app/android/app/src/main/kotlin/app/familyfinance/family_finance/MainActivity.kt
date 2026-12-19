package app.familyfinance.family_finance

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var onDeviceAi: OnDeviceAi? = null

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
