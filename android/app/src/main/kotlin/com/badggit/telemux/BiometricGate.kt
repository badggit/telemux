package com.badggit.telemux

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

// App-lock gate backed by a STRONG-only BiometricPrompt bound to a dedicated
// Keystore key. It replaces the local_auth gate, which asked for
// `biometricOnly` and therefore accepted BIOMETRIC_WEAK | BIOMETRIC_STRONG: on a
// device whose only enrolment is 2D face unlock, a photo opened the app and the
// attached session's scrollback with it.
//
// The gate key protects no data — it is a liveness token whose only job is to
// make the OS prove a Class 3 authentication happened. That is also why it may
// self-heal (see initEncryptCipher), unlike the credential KEK.
class BiometricGate {

    // Advisory only, and deliberately not a security check: the answer is a
    // point-in-time snapshot of enrolment, not a statement about the
    // authentication the OS will actually perform later. The real enforcement is
    // the cipher operation in authenticate(): the key is bound to
    // AUTH_BIOMETRIC_STRONG, so it cannot be used unless the OS authenticated a
    // Class 3 biometric. This value only drives UI copy.
    fun enrollmentStatus(context: Context): String {
        return try {
            when (
                BiometricManager.from(context)
                    .canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            ) {
                BiometricManager.BIOMETRIC_SUCCESS -> "enrolled"
                BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "not_enrolled"
                else -> "unavailable"
            }
        } catch (_: Exception) {
            "unavailable"
        }
    }

    // Shows the gate prompt and replies exactly once. Every reply carries a
    // fixed, non-sensitive message: error text from the framework or the
    // Keystore can name host state and never reaches the channel.
    fun authenticate(
        activity: FragmentActivity,
        activityVisible: Boolean,
        reason: String?,
        result: MethodChannel.Result,
    ) {
        if (!activityVisible) {
            result.error("foreground_required", "Host activity is not in the foreground", null)
            return
        }
        val cipher: Cipher = try {
            initEncryptCipher()
        } catch (_: GeneralSecurityException) {
            result.error("unavailable", "Biometric gate key is unavailable", null)
            return
        } catch (_: IOException) {
            result.error("unavailable", "Biometric gate key is unavailable", null)
            return
        }
        val slot = BiometricPromptCoordinator.tryBegin(ActivityPromptOwner(activity))
        if (slot == null) {
            result.error("auth_in_progress", "Another biometric prompt is active", null)
            return
        }
        val replied = AtomicBoolean(false)
        val executor = ContextCompat.getMainExecutor(activity)
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                if (!replied.compareAndSet(false, true)) {
                    return
                }
                slot.end()
                when (errorCode) {
                    BiometricPrompt.ERROR_LOCKOUT ->
                        result.error("lockout", "Too many attempts, try again later", null)
                    BiometricPrompt.ERROR_LOCKOUT_PERMANENT ->
                        result.error("lockout_permanent", "Biometric authentication is locked", null)
                    BiometricPrompt.ERROR_USER_CANCELED,
                    BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                    BiometricPrompt.ERROR_CANCELED ->
                        result.error("auth_canceled", "Authentication was canceled", null)
                    BiometricPrompt.ERROR_TIMEOUT ->
                        result.error("timeout", "Authentication timed out", null)
                    // The prompt could never have succeeded: no enrolment, or no
                    // usable sensor. Distinct from auth_failed so the app-lock
                    // surface can tell the user to enrol instead of retry.
                    BiometricPrompt.ERROR_NO_BIOMETRICS,
                    BiometricPrompt.ERROR_HW_NOT_PRESENT,
                    BiometricPrompt.ERROR_HW_UNAVAILABLE ->
                        result.error("unavailable", "Biometric authentication is unavailable", null)
                    else -> result.error("auth_failed", "Authentication failed", null)
                }
            }

            override fun onAuthenticationSucceeded(
                authenticationResult: BiometricPrompt.AuthenticationResult,
            ) {
                if (!replied.compareAndSet(false, true)) {
                    return
                }
                slot.end()
                val authenticatedCipher = authenticationResult.cryptoObject?.cipher
                if (authenticatedCipher == null) {
                    result.error("auth_failed", "Authentication failed", null)
                    return
                }
                try {
                    // Load-bearing, not ceremony. A success callback only says the
                    // prompt reported success; the Class 3 guarantee comes from
                    // the OS agreeing to release the key. The key is bound to
                    // AUTH_BIOMETRIC_STRONG, so this operation is what actually
                    // fails when the authentication did not meet that class. The
                    // output is a throwaway — only the fact that it succeeded
                    // carries meaning.
                    authenticatedCipher.doFinal(GATE_PAYLOAD)
                    result.success(true)
                } catch (_: GeneralSecurityException) {
                    result.error("auth_failed", "Authentication failed", null)
                }
            }

            // Non-terminal: the prompt stays up so the user can retry. The slot
            // is deliberately NOT released here — the operation is not finished.
            override fun onAuthenticationFailed() {
            }
        }
        try {
            val prompt = BiometricPrompt(activity, executor, callback)
            val subtitle = reason?.takeIf { it.isNotBlank() } ?: DEFAULT_SUBTITLE
            val promptInfo = BiometricPrompt.PromptInfo.Builder()
                .setTitle("Unlock TeleMux")
                .setSubtitle(subtitle)
                .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                .setNegativeButtonText("Cancel")
                .build()
            prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(cipher))
        } catch (_: Exception) {
            // The prompt never came up, so no callback will release the slot.
            // Gated by the same `replied` guard as the callbacks, so the slot is
            // released exactly once per acquisition. A slot held forever would
            // fail every later unlock AND every credential wrap/unwrap with
            // auth_in_progress — the gate's own recovery must not sit behind it.
            if (replied.compareAndSet(false, true)) {
                slot.end()
                result.error("auth_failed", "Biometric prompt could not be shown", null)
            }
        }
    }

    // Builds an ENCRYPT cipher, creating the gate key when absent, and heals a
    // key that a new biometric enrolment permanently invalidated.
    //
    // The self-heal is mandatory, not a convenience: the key carries
    // setInvalidatedByBiometricEnrollment(true), so enrolling a fingerprint
    // invalidates it. Without delete-and-recreate the gate would throw before it
    // could show a prompt, and the lock screen's only affordance is retry, which
    // would fail identically forever — the app bricked with its recovery behind
    // the gate. This is safe ONLY because the gate key protects no data. The
    // credential KEK's decrypt path must keep NOT healing, so that its
    // invalidation stays detectable and reportable as key_invalidated.
    private fun initEncryptCipher(): Cipher {
        return try {
            buildEncryptCipher(getOrCreateKey())
        } catch (_: KeyPermanentlyInvalidatedException) {
            deleteKeyQuietly()
            buildEncryptCipher(getOrCreateKey())
        }
    }

    private fun buildEncryptCipher(key: SecretKey): Cipher {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        return cipher
    }

    private fun getOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            ANDROID_KEYSTORE,
        )
        val builder = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
            .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        keyGenerator.init(builder.build())
        return keyGenerator.generateKey()
    }

    private fun deleteKeyQuietly() {
        try {
            val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            if (keyStore.containsAlias(KEY_ALIAS)) {
                keyStore.deleteEntry(KEY_ALIAS)
            }
        } catch (_: GeneralSecurityException) {
        } catch (_: IOException) {
        }
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"

        // Dedicated to the gate. NEVER the credential KEK alias: the KEK protects
        // saved SSH credentials and must not be usable — nor healable — from here.
        private const val KEY_ALIAS = "telemux.biometric.gate.v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val DEFAULT_SUBTITLE = "Confirm your biometric to unlock TeleMux"
        private val GATE_PAYLOAD = byteArrayOf(0)
    }
}
