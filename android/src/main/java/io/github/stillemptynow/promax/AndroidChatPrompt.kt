package io.github.stillemptynow.promax

import android.annotation.TargetApi
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.os.Looper
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver

// Deliberately not installed by MainActivity. A future host must supply its
// authoritative live navigation entry, never a captured request as "current".
internal fun MainActivity.createChatUnlockGate(route: () -> ChatRoute?): ChatUnlockGate {
    check(Looper.myLooper() === Looper.getMainLooper())
    val client = (application as ProMaxApplication).session
    val gate = ChatUnlockGate(
        currentRoute = {
            route()?.takeIf { client.currentSendScope(it.scope.chat) == it.scope }
        },
        scene = {
            when {
                isFinishing || isDestroyed || !lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) ->
                    ChatLockPolicy.Scene.BACKGROUND
                !canSendVisibleReadReceipt() -> ChatLockPolicy.Scene.INACTIVE
                else -> ChatLockPolicy.Scene.ACTIVE
            }
        },
        prompt = ChatPrompt { finish ->
            if (Build.VERSION.SDK_INT >= 30) StrongChatPrompt.start(this, finish)
            else {
                finish(PromptResult.UNSUPPORTED)
                ({})
            }
        }
    )
    lifecycle.addObserver(LifecycleEventObserver { _, event ->
        when (event) {
            Lifecycle.Event.ON_PAUSE, Lifecycle.Event.ON_STOP, Lifecycle.Event.ON_DESTROY -> gate.revoke()
            else -> Unit
        }
    })
    return gate
}

// The platform selects the modality. No device credential or weak fallback.
@TargetApi(30)
internal object StrongChatPrompt {
    fun failure(code: Int): PromptResult = when (code) {
        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED -> PromptResult.CANCELLED
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> PromptResult.LOCKOUT
        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS -> PromptResult.NOT_ENROLLED
        BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT -> PromptResult.NO_HARDWARE
        BiometricPrompt.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED -> PromptResult.SECURITY_UPDATE
        else -> PromptResult.UNAVAILABLE
    }

    fun outcome(type: Int?): PromptResult =
        if (type == BiometricPrompt.AUTHENTICATION_RESULT_TYPE_BIOMETRIC) PromptResult.BIOMETRIC
        else PromptResult.DENIED

    fun start(host: MainActivity, finish: (PromptResult) -> Unit): () -> Unit {
        val strong = BiometricManager.Authenticators.BIOMETRIC_STRONG
        val status = host.getSystemService(BiometricManager::class.java)?.canAuthenticate(strong)
        if (status != BiometricManager.BIOMETRIC_SUCCESS) {
            finish(status?.let(::failure) ?: PromptResult.UNAVAILABLE)
            return {}
        }
        val signal = CancellationSignal()
        val executor = host.mainExecutor
        val prompt = BiometricPrompt.Builder(host)
            .setTitle("Открыть защищённый чат")
            .setAllowedAuthenticators(strong)
            .setNegativeButton("Отмена", executor) { _, _ -> finish(PromptResult.CANCELLED) }
            .build()
        prompt.authenticate(signal, executor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationError(code: Int, message: CharSequence?) = finish(failure(code))

            // A mismatch is nonterminal. Android owns retries and lockout.
            override fun onAuthenticationFailed() = Unit

            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                finish(outcome(result?.authenticationType))
            }
        })
        return signal::cancel
    }
}
