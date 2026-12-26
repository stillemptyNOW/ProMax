package io.github.stillemptynow.promax

import android.app.Activity
import android.app.Application.ActivityLifecycleCallbacks
import android.os.Bundle
import org.json.JSONArray
import org.json.JSONObject

/** Included ONLY in the screenshots APK. Never reads a production account. */
internal class CaptureApplication : ProMaxApplication(), OfflineUiSnapshotSource {
    override var uiSnapshot: OfflineUiSnapshot = scene("login")
        private set
    override var designPreview: OfflineUiDesignPreview? = null
        private set

    override fun onCreate() {
        super.onCreate()
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            // API 29+. The CI AVD uses API 35. This fires before MainActivity
            // creates/composes the lazy session; each capture starts a new process.
            override fun onActivityPreCreated(activity: Activity, state: Bundle?) {
                if (activity is MainActivity) {
                    val name = activity.intent.getStringExtra("visual_scene") ?: "login"
                    uiSnapshot = scene(name)
                    designPreview = when (name) {
                        "demo-media" -> CaptureDesignPreview(OfflineDesignScene.MEDIA)
                        "demo-security" -> CaptureDesignPreview(OfflineDesignScene.SECURITY)
                        "demo-profile" -> CaptureDesignPreview(OfflineDesignScene.PROFILE)
                        "demo-rooms" -> CaptureDesignPreview(OfflineDesignScene.ROOMS)
                        else -> null
                    }
                    // Seed the actual app theme preference in the separate screenshot
                    // package only, never modify normal ProMax's preferences.
                    val previewVault = Vault(this@CaptureApplication)
                    previewVault.save(JSONObject().put("appearance", "oled").toString())
                    check(JSONObject(previewVault.read()).optString("appearance") == "oled")
                }
            }
            override fun onActivityCreated(a: Activity, s: Bundle?) = Unit
            override fun onActivityStarted(a: Activity) = Unit
            override fun onActivityResumed(a: Activity) = Unit
            override fun onActivityPaused(a: Activity) = Unit
            override fun onActivityStopped(a: Activity) = Unit
            override fun onActivitySaveInstanceState(a: Activity, s: Bundle) = Unit
            override fun onActivityDestroyed(a: Activity) = Unit
        })
    }

    private fun scene(name: String): OfflineUiSnapshot {
        when (name) {
            "login" -> return OfflineUiSnapshot(Stage.PHONE)
            "code" -> return OfflineUiSnapshot(Stage.CODE)
            "offline" -> return OfflineUiSnapshot(Stage.OFFLINE)
        }
        require(name in setOf("rooms", "conversation", "incoming", "contacts", "calls", "settings", "profile", "self-profile",
            "demo-media", "demo-security", "demo-profile", "demo-rooms"))
        val time = 1767100200000L
        val viewer = 901L
        val peer = 902L
        val room = 101L
        val last = "Макет: https://example.com/design"
        val messages = listOf(
            Line("1", peer, time - 120000, "Посмотрим макет вместе?", null, false, JSONArray(), 0L),
            Line("2", viewer, time - 60000, "Да, открыл тестовую сборку.", "Посмотрим макет вместе?", false, JSONArray(), 0L),
            Line("3", peer, time, last, null, false, JSONArray(), 0L)
        )
        return OfflineUiSnapshot(
            stage = Stage.READY, viewer = viewer,
            names = mapOf(viewer to "Автор примера", peer to "Мира Демо", 903L to "Лев Демо"),
            rooms = listOf(
                Room(room, "Демо-диалог", last, time, false, peer),
                Room(102L, "Дизайн-группа", "Новый вариант иконки", time - 3600000, true),
                Room(103L, "Планы команды", "Обсудим завтра", time - 7200000, false, 903L),
                Room(104L, "Демо-канал", "Тестовый анонс", time - 10800000, false)
            ),
            history = mapOf(room to messages),
            openRoom = if (name in setOf("conversation", "demo-media", "demo-security")) room else null,
            incoming = name == "incoming",
            calls = listOf(CallRecord(peer, "Пропущен", time), CallRecord(903L, "Исходящий", time - 3600000)),
            // Fixed invented profile dates. These are isolated screenshots, not real MAX IDs.
            contacts = mapOf(viewer to ContactMetadata(viewer, "Автор примера", 1751284800000L),
                peer to ContactMetadata(peer, "Мира Демо", 1753995600000L))
        )
    }
}
