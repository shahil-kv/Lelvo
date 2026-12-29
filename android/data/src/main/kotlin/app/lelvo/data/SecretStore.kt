package app.lelvo.data

import android.app.KeyguardManager
import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import app.lelvo.core.support.AppLog
import app.lelvo.telegram.DatabaseKeyStore
import app.lelvo.telegram.StoredKey
import java.io.File
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.PublicKey
import java.security.SecureRandom
import java.security.spec.MGF1ParameterSpec
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import javax.crypto.spec.SecretKeySpec

/**
 * Small secrets (Telegram's database key, later the library's master key) sealed with an AES key that never leaves
 * the Android Keystore. The Android counterpart of the iOS Keychain store. Files live in the app's no-backup folder,
 * so they never travel to another phone through Android backup (the iOS app excludes them from backup too).
 */
class SecretStore(context: Context) {
    private val appContext = context.applicationContext
    private val dir = File(appContext.noBackupFilesDir, "secrets").apply { mkdirs() }

    sealed interface Read {
        data class Found(val value: ByteArray) : Read
        data object Missing : Read
        data object Failed : Read
    }

    private fun secretFile(name: String, ext: String = "bin"): File {
        require(SAFE_NAME.matches(name)) { "Invalid secret name" }
        return File(dir, "$name.$ext")
    }

    fun exists(name: String): Boolean = secretFile(name).isFile

    fun read(name: String): Read {
        val file = secretFile(name)
        if (!file.exists()) return Read.Missing
        return try {
            val blob = file.readBytes()
            val key = wrapKey(create = false) ?: return Read.Failed
            val aad = name.toByteArray(Charsets.UTF_8)
            // V2 blobs carry MAGIC_V2 and bind the secret name as GCM AAD.
            if (hasPrefix(blob, MAGIC_V2) && blob.size > MAGIC_V2.size + IV) {
                try {
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, blob, MAGIC_V2.size, IV))
                    cipher.updateAAD(aad)
                    return Read.Found(cipher.doFinal(blob, MAGIC_V2.size + IV, blob.size - MAGIC_V2.size - IV))
                } catch (_: Exception) {
                    // Fall through to legacy format in case a legacy random IV collided with MAGIC_V2.
                }
            }
            // Legacy V1 blobs (pre-AAD): decrypt without AAD; next write migrates to V2.
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, blob, 0, IV))
            Read.Found(cipher.doFinal(blob, IV, blob.size - IV))
        } catch (e: Exception) {
            // Never treat this as missing: making a new secret here would lose what the old one protected.
            AppLog.warn("Couldn't read a secret (${e.javaClass.simpleName})")
            Read.Failed
        }
    }

    fun write(name: String, value: ByteArray) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, wrapKey(create = true))
        cipher.updateAAD(name.toByteArray(Charsets.UTF_8))
        val blob = MAGIC_V2 + cipher.iv + cipher.doFinal(value)
        atomicWrite(name, blob)
    }

    /**
     * Encrypts [value] under a Keystore RSA key ([RECOVERY_ALIAS]) whose private key requires recent user
     * authentication (biometric or device credential). Because encryption uses the public key, saving works
     * during library setup without a BiometricPrompt, while [readAuthBound] enforces hardware auth on read.
     * Returns false if the device has no screen lock set.
     */
    fun writeAuthBound(name: String, value: ByteArray): Boolean {
        val keyguard = appContext.getSystemService(KeyguardManager::class.java)
        if (keyguard?.isDeviceSecure != true) return false
        return try {
            val publicKey = recoveryPublicKey(create = true) ?: return false
            val dek = ByteArray(32).also { SecureRandom().nextBytes(it) }
            try {
                val aes = Cipher.getInstance(TRANSFORMATION)
                aes.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"))
                aes.updateAAD(name.toByteArray(Charsets.UTF_8))
                val iv = aes.iv
                val ct = aes.doFinal(value)

                val rsa = Cipher.getInstance(RSA_TRANSFORMATION)
                rsa.init(Cipher.ENCRYPT_MODE, publicKey, OAEP_SPEC)
                val wrappedDek = rsa.doFinal(dek)
                val len = byteArrayOf(((wrappedDek.size ushr 8) and 0xFF).toByte(), (wrappedDek.size and 0xFF).toByte())
                atomicWrite(name, MAGIC_AUTH_V1 + len + wrappedDek + iv + ct)
                true
            } finally {
                dek.fill(0)
            }
        } catch (e: Exception) {
            AppLog.warn("Couldn't save an auth-bound secret (${e.javaClass.simpleName})")
            false
        }
    }

    /**
     * Reads a secret written by [writeAuthBound]. Call only right after authenticating the user with
     * BiometricPrompt; Android Keystore refuses decryption if the auth window has expired.
     * Legacy blobs previously saved via [write] are transparently read and migrated to auth-bound storage.
     */
    fun readAuthBound(name: String): Read {
        val file = secretFile(name)
        if (!file.exists()) return Read.Missing
        val blob = try {
            file.readBytes()
        } catch (e: Exception) {
            AppLog.warn("Couldn't read an auth-bound secret (${e.javaClass.simpleName})")
            return Read.Failed
        }
        if (!hasPrefix(blob, MAGIC_AUTH_V1)) {
            val legacy = read(name)
            if (legacy is Read.Found) {
                runCatching { writeAuthBound(name, legacy.value) }
            }
            return legacy
        }
        return try {
            val headerLen = MAGIC_AUTH_V1.size + 2
            if (blob.size <= headerLen + IV) return Read.Failed
            val wrappedLen = ((blob[MAGIC_AUTH_V1.size].toInt() and 0xFF) shl 8) or
                (blob[MAGIC_AUTH_V1.size + 1].toInt() and 0xFF)
            val ivOffset = headerLen + wrappedLen
            if (wrappedLen <= 0 || blob.size <= ivOffset + IV) return Read.Failed
            val privateKey = recoveryPrivateKey() ?: return Read.Failed
            val rsa = Cipher.getInstance(RSA_TRANSFORMATION)
            rsa.init(Cipher.DECRYPT_MODE, privateKey, OAEP_SPEC)
            val dek = rsa.doFinal(blob, headerLen, wrappedLen)
            try {
                val aes = Cipher.getInstance(TRANSFORMATION)
                aes.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, blob, ivOffset, IV))
                aes.updateAAD(name.toByteArray(Charsets.UTF_8))
                Read.Found(aes.doFinal(blob, ivOffset + IV, blob.size - ivOffset - IV))
            } finally {
                dek.fill(0)
            }
        } catch (e: Exception) {
            AppLog.warn("Couldn't read an auth-bound secret (${e.javaClass.simpleName})")
            Read.Failed
        }
    }

    fun delete(name: String) { secretFile(name).delete() }

    private fun atomicWrite(name: String, blob: ByteArray) {
        val tmp = secretFile(name, "tmp")
        try {
            tmp.writeBytes(blob)
            // Rename is atomic: a crash mid-write never leaves half a secret behind.
            check(tmp.renameTo(secretFile(name))) { "Couldn't save a secret" }
        } finally {
            if (tmp.exists()) tmp.delete()
        }
    }

    private fun wrapKey(create: Boolean): SecretKey? = synchronized(keyLock) {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getEntry(ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        if (!create) return null
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        gen.generateKey()
    }

    private fun recoveryPublicKey(create: Boolean): PublicKey? = synchronized(keyLock) {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        ks.getCertificate(RECOVERY_ALIAS)?.publicKey?.let { return it }
        if (!create) return null
        val builder = KeyGenParameterSpec.Builder(
            RECOVERY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(2048)
            .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_SHA1)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_RSA_OAEP)
            .setUserAuthenticationRequired(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setUserAuthenticationParameters(
                RECOVERY_AUTH_VALIDITY_SECONDS,
                KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL,
            )
        } else {
            @Suppress("DEPRECATION")
            builder.setUserAuthenticationValidityDurationSeconds(RECOVERY_AUTH_VALIDITY_SECONDS)
        }
        val gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_RSA, "AndroidKeyStore")
        gen.initialize(builder.build())
        gen.generateKeyPair().public
    }

    private fun recoveryPrivateKey(): PrivateKey? = synchronized(keyLock) {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getEntry(RECOVERY_ALIAS, null) as? KeyStore.PrivateKeyEntry)?.privateKey
    }

    private fun hasPrefix(blob: ByteArray, prefix: ByteArray): Boolean {
        if (blob.size < prefix.size) return false
        for (i in prefix.indices) if (blob[i] != prefix[i]) return false
        return true
    }

    /** Telegram's database key, with the read states TDLib start-up needs. */
    fun telegramDatabaseKeys(): DatabaseKeyStore = object : DatabaseKeyStore {
        override fun read(): StoredKey = when (val r = read(TD_DATABASE_KEY)) {
            is Read.Found -> StoredKey.Found(r.value)
            Read.Missing -> StoredKey.Missing
            Read.Failed -> StoredKey.Failed
        }
        override fun write(key: ByteArray) = write(TD_DATABASE_KEY, key)
    }

    private companion object {
        val keyLock = Any()
        const val ALIAS = "lelvo.secrets.v1"
        const val RECOVERY_ALIAS = "lelvo.recovery.v1"
        const val RECOVERY_AUTH_VALIDITY_SECONDS = 15
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val RSA_TRANSFORMATION = "RSA/ECB/OAEPWithSHA-256AndMGF1Padding"
        val OAEP_SPEC = OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT)
        val MAGIC_V2 = byteArrayOf('L'.code.toByte(), 'S'.code.toByte(), 2)
        val MAGIC_AUTH_V1 = byteArrayOf('L'.code.toByte(), 'R'.code.toByte(), 1)
        const val IV = 12
        const val TD_DATABASE_KEY = "td-database-key"
        val SAFE_NAME = Regex("^[A-Za-z0-9._-]+$")
    }
}
