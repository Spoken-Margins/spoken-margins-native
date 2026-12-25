package com.spokenmargins.data.sharing

import android.annotation.SuppressLint
import android.content.Context
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.StandardIntegrityManager.PrepareIntegrityTokenRequest
import com.google.android.play.core.integrity.StandardIntegrityManager.StandardIntegrityTokenRequest
import com.google.android.gms.tasks.Task
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.coroutines.suspendCoroutine

/** What only this phone can say: its install key, and Google's word that the app and phone are genuine. */
interface LinkProof {
    /** The install key's public half, as the 65-byte uncompressed point. Made on first use. */
    fun publicKey(): ByteArray

    /** A DER ECDSA signature over SHA-256 of [data]. */
    fun sign(data: ByteArray): ByteArray

    /** A Play Integrity token bound to [requestHash]. Google sees each one. */
    suspend fun integrityToken(requestHash: String): String

    /** SHA-256, in hex, of Android's ID for this app: the same after a reinstall, so reports still count. */
    fun phoneMark(): String
}

/** The key lives in the Android Keystore and can't leave the phone. */
class PlayLinkProof(context: Context, private val cloudProject: Long) : LinkProof {
    private val context = context.applicationContext

    private fun keyStore() = KeyStore.getInstance(STORE).apply { load(null) }

    override fun publicKey(): ByteArray {
        val store = keyStore()
        val existing = store.getCertificate(ALIAS)?.publicKey
        val key = existing ?: KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE).run {
            initialize(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .build(),
            )
            generateKeyPair().public
        }
        // The X.509 form ends with the point itself.
        return key.encoded.takeLast(65).toByteArray()
    }

    override fun sign(data: ByteArray): ByteArray = Signature.getInstance("SHA256withECDSA").run {
        initSign(keyStore().getKey(ALIAS, null) as PrivateKey)
        update(data)
        sign()
    }

    override suspend fun integrityToken(requestHash: String): String {
        val provider = IntegrityManagerFactory.createStandard(context)
            .prepareIntegrityToken(PrepareIntegrityTokenRequest.builder().setCloudProjectNumber(cloudProject).build())
            .done()
        return provider.request(StandardIntegrityTokenRequest.builder().setRequestHash(requestHash).build()).done().token()
    }

    private suspend fun <T> Task<T>.done(): T = suspendCoroutine { next ->
        addOnSuccessListener { next.resume(it) }
        addOnFailureListener { next.resumeWithException(it) }
    }

    @SuppressLint("HardwareIds")
    override fun phoneMark(): String {
        val id = checkNotNull(Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID))
        return MessageDigest.getInstance("SHA-256").digest("spokenmargins-phone-v1\n$id".toByteArray())
            .joinToString("") { "%02x".format(it) }
    }

    private companion object {
        const val STORE = "AndroidKeyStore"
        const val ALIAS = "spokenmargins.links"
    }
}
