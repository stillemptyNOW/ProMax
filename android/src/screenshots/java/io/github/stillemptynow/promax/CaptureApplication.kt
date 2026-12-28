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
            "parity-conversation" -> return sharedConversationParityFixture()
            "login" -> return OfflineUiSnapshot(Stage.PHONE)
            "code" -> return OfflineUiSnapshot(Stage.CODE)
            "offline" -> return OfflineUiSnapshot(Stage.OFFLINE)
        }
        require(name in setOf("rooms", "conversation", "incoming", "contacts", "calls", "settings", "profile", "self-profile",
            "demo-media", "demo-security", "demo-profile", "demo-rooms", "channels", "archive-selection", "badge-optin", "badge-confirmed", "badge-revoked"))
        val time = 1767100200000L
        val viewer = 901L
        val peer = 902L
        val room = 101L
        val last = "Посмотри, здесь собрала всё: https://example.com/design"
        val proof = ReceiptScope(viewer,0,room)
        // These are invented wire-shaped fixtures, not a live receipt. Pass
        // through the production validators to exercise both receipt glyphs.
        fun message(id:Long,sender:Long,at:Long,text:String,quote:String?=null):Line {
            val row=JSONObject().put("id",id).put("sender",sender).put("time",at).put("chatId",room)
            val confirmed=if (sender == viewer) checkNotNull(proof.confirmed(row,JSONObject().put("chatId",room))) else null
            return Line(id.toString(),sender,at,text,quote,false,JSONArray(),0L,confirmed=confirmed)
        }
        val messages = if (name == "demo-media" || name == "demo-security") listOf(
            message(1,peer,time-180000,"Посмотрим макет вместе?"),
            message(2,viewer,time-120000,"Да, давай вечером.","Посмотрим макет вместе?"),
            message(3,peer,time,last)
        ) else listOf(
            message(1,peer,time-540000,"привет!"),
            message(2,viewer,time-480000,"привет, как дела?"),
            message(3,peer,time-420000,"всё хорошо, наконец-то закончила оформление"),
            message(4,viewer,time-360000,"выглядит классно ♥"),
            message(5,peer,time-300000,"Посмотрим макет вместе?"),
            message(6,viewer,time-240000,"Да, давай вечером.","Посмотрим макет вместе?"),
            *if (name=="conversation") arrayOf(message(67,viewer,time-220000,"Напишу, когда поеду.")) else emptyArray(),
            message(7,peer,time,last),
            *if (name=="conversation") arrayOf(message(78,viewer,time+30000,"Хорошо, жду")) else emptyArray(),
            message(8,viewer,time+60000,"Спасибо, уже открываю")
        )
        val dialog = JSONObject().put("id",room).put("type","DIALOG")
            .put("participants",JSONObject().put(viewer.toString(),time).put(peer.toString(),time-120000))
        val peerProof = checkNotNull(PeerReceipt.snapshot(proof,dialog,null))
        val latest = messages.last()
        val showFolders = name in setOf("rooms","demo-rooms","channels","archive-selection")
        val archivedRoom = Room(109L,"Семейный чат","Увидимся в воскресенье",time+120000,false,folderType="GROUP")
        val fixture = if (showFolders) OfflineFolderFixture(
            """{"folderSync":1,"foldersOrder":["dialogs","groups","channels"],"folders":[
                {"id":"dialogs","title":"Личные","filters":[4]},
                {"id":"groups","title":"Группы","filters":[3]},
                {"id":"channels","title":"Каналы","filters":[2]}
            ]}""",setOf(archivedRoom.id)
        ) else null
        return OfflineUiSnapshot(
            stage = Stage.READY, viewer = viewer,
            names = mapOf(viewer to "Саша", peer to "Мира", 903L to "Лев", 904L to "Аня", 905L to "Никита"),
            rooms = listOf(
                Room(room,"Мира",latest.text,latest.time,false,peer,receipt=peerProof,folderType="DIALOG"),
                Room(102L,"Студия","Ольга: новые варианты готовы",time-240000,true,folderType="GROUP"),
                Room(103L,"Лев","созвонимся завтра?",time-360000,false,903L,folderType="DIALOG"),
                Room(104L,"Дневник дизайна","Новые заметки о типографике",time-540000,false,folderType="CHANNEL"),
                Room(105L,"Аня","спасибо!",time-840000,false,904L,folderType="DIALOG"),
                Room(106L,"Никита","точно, уже посмотрел",time-1080000,false,905L,folderType="DIALOG"),
                Room(107L,"Команда","Миша: буду через 10 минут",time-1800000,false,folderType="GROUP"),
                Room(108L,"Кино и музыка","Новая подборка на выходные",time-2400000,false,folderType="CHANNEL")
            ) + if (showFolders) listOf(archivedRoom) else emptyList(),
            history = mapOf(room to messages),
            openRoom = if (name in setOf("conversation","demo-media","demo-security")) room else null,
            incoming = name == "incoming",
            calls = listOf(CallRecord(peer,"Пропущен",time),CallRecord(903L,"Исходящий",time-3600000)),
            // Fixed invented profile dates. These are isolated screenshots, not real MAX IDs.
            contacts = mapOf(viewer to ContactMetadata(viewer,"Саша",1751284800000L),
                peer to ContactMetadata(peer,"Мира",1753995600000L)),
            folderFixture=fixture,
            badgeFixture=name in setOf("badge-optin","badge-confirmed","badge-revoked")
        )
    }
}
