package io.github.stillemptynow.promax

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64

/** Future explicit ProMax-only sign-in. Never called by MAX, and never exports a private key. */
internal object BadgeDeviceKey {
    private const val alias="ProMax.Badge.Auth.P256.v1"
    private fun store()=KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    fun createIfExplicitlyRequested():String {
        val store=store()
        if (!store.containsAlias(alias)) KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC,"AndroidKeyStore").apply {
            initialize(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1")).setDigests(KeyProperties.DIGEST_SHA256).build())
        }.generateKeyPair()
        return publicKey()
    }
    fun publicKey():String {
        val key=store().getCertificate(alias).publicKey as ECPublicKey
        check(key.params.curve.field.fieldSize==256)
        fun coordinate(value:java.math.BigInteger):ByteArray {
            val bytes=value.toByteArray().let { if (it.size==33 && it[0]==0.toByte()) it.copyOfRange(1,33) else it }
            check(bytes.size<=32)
            return ByteArray(32-bytes.size)+bytes
        }
        return Base64.getUrlEncoder().withoutPadding().encodeToString(byteArrayOf(4)+coordinate(key.w.affineX)+coordinate(key.w.affineY))
    }
    fun sign(purpose:String, identity:String?, challenge:String):String {
        val transcript=BadgeAuthTranscript.bytes(purpose,identity,publicKey(),challenge)
        val key=store().getKey(alias,null) as java.security.PrivateKey
        return Base64.getUrlEncoder().withoutPadding().encodeToString(Signature.getInstance("SHA256withECDSA").run {
            initSign(key); update(transcript); sign()
        })
    }
    fun deleteAfterConfirmedServiceDeletion() { store().deleteEntry(alias) }
}
