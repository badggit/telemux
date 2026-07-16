package com.badggit.telemux

import android.app.KeyguardManager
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
import javax.crypto.spec.GCMParameterSpec

// Biometric-bound AES-256-GCM key-encryption-key (KEK) living in the Android
// Keystore. Every wrap/unwrap requires a fresh STRONG biometric because the key
// is generated with auth-per-use. All failures are mapped to the typed error
// codes defined by the MethodChannel contract and the channel is never crashed.
class BiometricKeyStore {

    // Reports whether a usable strong biometric KEK can be created/used on this
    // device. Never throws: any failure resolves to "unavailable".
    fun status(context: Context): String {
        return try {
            val keyguard = context.getSystemService(KeyguardManager::class.java)
            val deviceSecure = keyguard?.isDeviceSecure == true
            val strongBiometricReady = BiometricManager.from(context)
                .canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                BiometricManager.BIOMETRIC_SUCCESS
            if (deviceSecure && strongBiometricReady) "available" else "unavailable"
        } catch (_: Exception) {
            "unavailable"
        }
    }

    // Reports whether the credential KEK is still usable WITHOUT authenticating
    // and WITHOUT self-healing, so the caller can detect an enrollment-driven
    // invalidation without spending the user's fingerprint. An ENCRYPT_MODE init
    // needs no stored IV and, for an auth-bound key, the Keystore validates the
    // key eagerly at init: an enrollment change surfaces as
    // KeyPermanentlyInvalidatedException synchronously, before any
    // BiometricPrompt (authentication is only required at doFinal). The cipher is
    // discarded; nothing is ever authenticated, encrypted, deleted, or recreated
    // here (unlike the wrap path, which may re-key). Codes mirror the unwrap
    // contract: "valid", "invalidated", "missing", "unavailable".
    fun probeCredentialKey(): String {
        return try {
            val key = loadKek() ?: throw MissingKeyException()
            buildEncryptCipher(key)
            "valid"
        } catch (_: KeyPermanentlyInvalidatedException) {
            "invalidated"
        } catch (_: MissingKeyException) {
            // Must stay ABOVE the GeneralSecurityException arm: Kotlin matches
            // catch arms in source order, and the ancestor would swallow it.
            "missing"
        } catch (_: GeneralSecurityException) {
            "unavailable"
        } catch (_: IOException) {
            "unavailable"
        }
    }

    fun wrap(
        activity: FragmentActivity,
        activityVisible: Boolean,
        data: ByteArray,
        result: MethodChannel.Result,
    ) {
        if (!activityVisible) {
            result.error("foreground_required", "Host activity is not in the foreground", null)
            return
        }
        val cipher: Cipher = try {
            initEncryptCipher()
        } catch (e: KeyPermanentlyInvalidatedException) {
            result.error("key_invalidated", e.message, null)
            return
        } catch (e: GeneralSecurityException) {
            result.error("unavailable", e.message, null)
            return
        } catch (e: IOException) {
            result.error("unavailable", e.message, null)
            return
        }
        authenticate(activity, cipher, result) { authenticatedCipher ->
            val ciphertext = authenticatedCipher.doFinal(data)
            authenticatedCipher.iv + ciphertext
        }
    }

    fun unwrap(
        activity: FragmentActivity,
        activityVisible: Boolean,
        blob: ByteArray,
        result: MethodChannel.Result,
    ) {
        if (!activityVisible) {
            result.error("foreground_required", "Host activity is not in the foreground", null)
            return
        }
        if (blob.size <= IV_LENGTH) {
            result.error("unavailable", "Malformed wrapped payload", null)
            return
        }
        val iv = blob.copyOfRange(0, IV_LENGTH)
        val ciphertext = blob.copyOfRange(IV_LENGTH, blob.size)
        val cipher: Cipher = try {
            initDecryptCipher(iv)
        } catch (e: KeyPermanentlyInvalidatedException) {
            result.error("key_invalidated", e.message, null)
            return
        } catch (e: MissingKeyException) {
            // Must stay ABOVE the GeneralSecurityException arm: Kotlin matches
            // catch arms in source order, and the ancestor would swallow it.
            result.error("key_missing", e.message, null)
            return
        } catch (e: GeneralSecurityException) {
            result.error("unavailable", e.message, null)
            return
        } catch (e: IOException) {
            result.error("unavailable", e.message, null)
            return
        }
        authenticate(activity, cipher, result) { authenticatedCipher ->
            authenticatedCipher.doFinal(ciphertext)
        }
    }

    fun deleteKey(result: MethodChannel.Result) {
        try {
            val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            if (keyStore.containsAlias(KEY_ALIAS)) {
                keyStore.deleteEntry(KEY_ALIAS)
            }
            result.success(null)
        } catch (e: GeneralSecurityException) {
            result.error("unavailable", e.message, null)
        } catch (e: IOException) {
            result.error("unavailable", e.message, null)
        }
    }

    // Shows the STRONG BiometricPrompt on the main thread and replies exactly
    // once. onSuccess turns the authenticated cipher into the reply bytes. The
    // prompt slot is acquired from BiometricPromptCoordinator and released on
    // every terminal path, including a synchronous launch failure: a slot held
    // forever would make every later prompt fail with auth_in_progress until the
    // process restarts.
    private fun authenticate(
        activity: FragmentActivity,
        cipher: Cipher,
        result: MethodChannel.Result,
        onSuccess: (Cipher) -> ByteArray,
    ) {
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
                    BiometricPrompt.ERROR_USER_CANCELED,
                    BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                    BiometricPrompt.ERROR_CANCELED ->
                        result.error("auth_canceled", errString.toString(), null)
                    else -> result.error("auth_failed", errString.toString(), null)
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
                    result.error("auth_failed", "Missing cipher after authentication", null)
                    return
                }
                try {
                    result.success(onSuccess(authenticatedCipher))
                } catch (e: GeneralSecurityException) {
                    result.error("auth_failed", e.message, null)
                }
            }

            // Non-terminal: the prompt stays up so the user can retry. The slot
            // is deliberately NOT released here — the operation is not finished.
            override fun onAuthenticationFailed() {
            }
        }
        try {
            val prompt = BiometricPrompt(activity, executor, callback)
            val promptInfo = BiometricPrompt.PromptInfo.Builder()
                .setTitle("Unlock TeleMux credentials")
                .setSubtitle("Confirm your fingerprint to access saved SSH credentials")
                .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                .setNegativeButtonText("Cancel")
                .build()
            prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(cipher))
        } catch (_: Exception) {
            // The prompt never came up, so no callback will release the slot.
            // Gated by the same `replied` guard as the callbacks, so the slot is
            // released exactly once per acquisition. The exception text may name
            // host state and is never surfaced.
            if (replied.compareAndSet(false, true)) {
                slot.end()
                result.error("auth_failed", "Biometric prompt could not be shown", null)
            }
        }
    }

    // Builds an ENCRYPT cipher, creating the KEK when absent. If a prior
    // enrollment change permanently invalidated the KEK, a fresh wrap can safely
    // regenerate it (any blobs wrapped with the old key were already lost).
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

    // Deliberately does NOT self-heal like initEncryptCipher: silently creating
    // a fresh KEK here would let cipher.init pass and doFinal fail with
    // AEADBadTagException after spending the user's fingerprint. Only the Dart
    // side knows about the wrapped blob, so Dart decides about regeneration.
    private fun initDecryptCipher(iv: ByteArray): Cipher {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        // `as?` yields null both when no entry exists and when the entry is not
        // a SecretKey. Conflating the two is deliberate: both states are
        // permanent and safely regenerable, so one failure code suffices.
        val key = keyStore.getKey(KEY_ALIAS, null) as? SecretKey
            ?: throw MissingKeyException()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher
    }

    // Loads the existing KEK without ever creating one. `as?` yields null both
    // when no entry exists and when it is not a SecretKey, so the caller treats a
    // present-but-unusable entry the same as absent. Used only by the read-only
    // probe path, which must never regenerate the key.
    private fun loadKek(): SecretKey? {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        return keyStore.getKey(KEY_ALIAS, null) as? SecretKey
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
        private const val KEY_ALIAS = "telemux.biometric.kek.v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val IV_LENGTH = 12
        private const val GCM_TAG_BITS = 128
    }
}

// The KEK entry is absent from the Keystore (or unusable as a SecretKey): a
// permanent failure. Existing wrapped blobs are unrecoverable and the key is
// safe to regenerate. Extends GeneralSecurityException DELIBERATELY: any catch
// site that is not updated to know this type keeps mapping it to the old
// conservative "unavailable", so unrecognized paths fail safe by default.
private class MissingKeyException : GeneralSecurityException("Biometric key entry is absent")
