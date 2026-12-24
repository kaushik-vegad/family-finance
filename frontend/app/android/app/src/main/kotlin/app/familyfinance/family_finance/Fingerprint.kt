package app.familyfinance.family_finance

import android.annotation.TargetApi
import android.app.Activity
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/**
 * Opens the app lock with a fingerprint. Android 11 and later.
 *
 * A key in Android's key store can only be used right after a fingerprint
 * match, and Android destroys it when a fingerprint is added to the phone. So
 * someone who adds their own finger still needs the app's PIN.
 *
 * Answers: "ok", "no" (cancelled, no match or not possible) or "changed" (the
 * fingerprints on the phone are not the ones it was turned on with).
 */
class Fingerprint(private val activity: Activity, messenger: BinaryMessenger) {
    private var cancel: CancellationSignal? = null

    init {
        MethodChannel(messenger, "family_finance/fingerprint").setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(available())
                "turnOn" -> ask(result, newKey = true)
                "ask" -> ask(result, newKey = false)
                else -> result.notImplemented()
            }
        }
    }

    private fun available(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        val manager = activity.getSystemService(BiometricManager::class.java) ?: return false
        return manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
            BiometricManager.BIOMETRIC_SUCCESS
    }

    private fun ask(result: MethodChannel.Result, newKey: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !available()) {
            result.success("no")
            return
        }
        var answered = false
        fun answer(value: String) {
            if (answered) return
            answered = true
            cancel = null
            result.success(value)
        }
        val cipher = try {
            Cipher.getInstance(TRANSFORMATION).apply {
                init(Cipher.ENCRYPT_MODE, if (newKey) createKey() else savedKey())
            }
        } catch (_: KeyPermanentlyInvalidatedException) {
            answer("changed")
            return
        } catch (_: Exception) {
            answer("no")
            return
        }
        try {
            show(cipher, ::answer)
        } catch (_: Exception) {
            answer("no")
        }
    }

    @TargetApi(Build.VERSION_CODES.R)
    private fun show(cipher: Cipher, answer: (String) -> Unit) {
        val signal = CancellationSignal()
        cancel = signal
        BiometricPrompt.Builder(activity)
            .setTitle("Unlock Family Finance")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .setNegativeButton("Use PIN", activity.mainExecutor) { _, _ -> answer("no") }
            .setConfirmationRequired(false)
            .build()
            .authenticate(
                BiometricPrompt.CryptoObject(cipher),
                signal,
                activity.mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(match: BiometricPrompt.AuthenticationResult) {
                        // Works only if Android really unlocked the key.
                        val unlocked = try {
                            match.cryptoObject?.cipher?.doFinal(ByteArray(1)) != null
                        } catch (_: Exception) {
                            false
                        }
                        answer(if (unlocked) "ok" else "no")
                    }

                    override fun onAuthenticationError(code: Int, message: CharSequence?) = answer("no")
                },
            )
    }

    /** The key made when this was turned on. Missing counts as changed. */
    private fun savedKey(): SecretKey {
        val store = KeyStore.getInstance(STORE).apply { load(null) }
        return store.getKey(ALIAS, null) as? SecretKey ?: throw KeyPermanentlyInvalidatedException()
    }

    @TargetApi(Build.VERSION_CODES.R)
    private fun createKey(): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
        generator.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setUserAuthenticationRequired(true)
                .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
                .setInvalidatedByBiometricEnrollment(true)
                .build(),
        )
        return generator.generateKey()
    }

    fun close() {
        cancel?.cancel()
        cancel = null
    }

    private companion object {
        const val STORE = "AndroidKeyStore"
        const val ALIAS = "family_finance_fingerprint"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
