package app.familyfinance.family_finance

import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypts the figures kept on the phone for a quick start. The key is made
 * and held by Android's key store and cannot be read out, not even by this
 * app. Any failure answers null, and then nothing is kept or shown.
 */
class SnapshotCrypto(messenger: BinaryMessenger) {
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    init {
        MethodChannel(messenger, "family_finance/snapshot_crypto").setMethodCallHandler { call, result ->
            val text = call.argument<String>("text") ?: ""
            when (call.method) {
                "seal" -> run(result) { seal(text) }
                "open" -> run(result) { open(text) }
                else -> result.notImplemented()
            }
        }
    }

    private fun run(result: MethodChannel.Result, block: () -> String) {
        executor.execute {
            val value = try {
                block()
            } catch (_: Exception) {
                null
            }
            main.post { result.success(value) }
        }
    }

    fun close() {
        executor.shutdown()
    }

    internal companion object {
        private const val STORE = "AndroidKeyStore"
        private const val ALIAS = "family_finance_snapshot"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val IV_BYTES = 12

        private fun key(): SecretKey {
            val store = KeyStore.getInstance(STORE).apply { load(null) }
            (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
            val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
            generator.init(
                KeyGenParameterSpec.Builder(
                    ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                )
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build(),
            )
            return generator.generateKey()
        }

        /** The key store picks a new IV each time; it is kept in front of the text. */
        fun seal(text: String): String {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key())
            val sealed = cipher.doFinal(text.toByteArray(Charsets.UTF_8))
            return Base64.encodeToString(cipher.iv + sealed, Base64.NO_WRAP)
        }

        fun open(text: String): String {
            val bytes = Base64.decode(text, Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, IV_BYTES))
            return String(cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES), Charsets.UTF_8)
        }
    }
}
