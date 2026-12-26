package io.github.stillemptynow.promax

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import androidx.compose.runtime.*
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.*
import okhttp3.*
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONArray
import org.json.JSONObject
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.random.Random

internal data class Room(val id:Long,val title:String,val preview:String,val time:Long,val muted:Boolean)
internal data class Line(val id:String,val sender:Long,val time:Long,val text:String)
internal enum class Stage { PHONE, CODE, PASSWORD, SYNC, READY, OFFLINE }
private fun fields(vararg pairs: Pair<String,Any>) = JSONObject().apply { pairs.forEach { put(it.first,it.second) } }
private fun JSONArray?.objects() = if (this==null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }

internal class MaxClient(private val app:Application): AndroidViewModel(app) {
    var stage by mutableStateOf(Stage.PHONE)
        private set
    var busy by mutableStateOf(false)
        private set
    var issue by mutableStateOf<String?>(null)
    var incoming by mutableStateOf(false)
    var self by mutableLongStateOf(0L)
        private set
    var rooms by mutableStateOf<Map<Long,Room>>(emptyMap())
        private set
    var names by mutableStateOf<Map<Long,String>>(emptyMap())
        private set
    val history = mutableStateMapOf<Long,List<Line>>()
    val exhausted = mutableStateMapOf<Long,Boolean>()
    val fetching = mutableStateMapOf<Long,Boolean>()
    private val vault = Vault(app, "session")
    private val prefs = app.getSharedPreferences("max",0)
    private var challenge = ""
    private val http = OkHttpClient.Builder().connectTimeout(15,TimeUnit.SECONDS)
        .pingInterval(30,TimeUnit.SECONDS).followRedirects(false).followSslRedirects(false).build()
    private var socket: WebSocket? = null
    private var sequence = 0
    private var generation = 0
    private val pending = mutableMapOf<Int,Pair<Int,CompletableDeferred<JSONObject>>>()
    private val notifications = app.getSystemService(NotificationManager::class.java)
    var alerts by mutableStateOf(prefs.getBoolean("alerts",false))
        private set

    fun changeAlerts(enabled:Boolean) {
        prefs.edit().putBoolean("alerts",enabled).apply()
        alerts = enabled
    }

    init {
        notifications.createNotificationChannel(NotificationChannel("max-events","События MAX",NotificationManager.IMPORTANCE_HIGH))
        authenticate("")
    }

    private fun close() {
        generation++
        socket?.cancel()
        socket = null
        pending.values.forEach { it.second.completeExceptionally(IllegalStateException()) }
        pending.clear()
        fetching.clear()
    }

    override fun onCleared() {
        close()
        http.connectionPool.evictAll()
        super.onCleared()
    }

    private fun lost(ws:WebSocket) {
        if (ws !== socket) return
        close()
        stage = Stage.OFFLINE
        issue = "Связь с MAX прервалась. Повторите подключение."
    }

    private val listener = object:WebSocketListener() {
        override fun onFailure(webSocket: WebSocket,t:Throwable,response:Response?) {
            viewModelScope.launch { lost(webSocket) }
        }
        override fun onClosing(webSocket:WebSocket,code:Int,reason:String) {
            viewModelScope.launch { lost(webSocket) }
        }
        override fun onMessage(webSocket:WebSocket,text:String) {
            viewModelScope.launch { lost(webSocket) }
        }
        override fun onMessage(webSocket:WebSocket,bytes:ByteString) {
            val frame = runCatching { MaxWire.decode(bytes.toByteArray()) }.getOrNull()
            viewModelScope.launch {
                if (webSocket !== socket) return@launch
                if (frame == null) { lost(webSocket); return@launch }
                if (frame.cmd == 0) {
                    if (frame.op == 1) webSocket.send(MaxWire.packet(1,frame.seq,null,1).toByteString())
                    else event(frame)
                } else {
                    val request = pending.remove(frame.seq) ?: return@launch
                    if (request.first != frame.op || frame.cmd != 1 || frame.fields.opt("error") is String)
                        request.second.completeExceptionally(IllegalStateException())
                    else request.second.complete(frame.fields)
                }
            }
        }
    }

    private suspend fun request(op:Int, body:JSONObject):JSONObject {
        val channel = checkNotNull(socket)
        if (sequence >= 65535) { lost(channel); error("Reconnect") }
        val id = ++sequence
        val response = CompletableDeferred<JSONObject>()
        pending[id] = op to response
        try {
            check(channel.send(MaxWire.packet(op,id,body).toByteString()))
            return withTimeout(25000) { response.await() }
        } finally { if (pending[id]?.second === response) pending.remove(id) }
    }

    private suspend fun connect() {
        close()
        sequence = 0
        val device = prefs.getString("device",null) ?: UUID.randomUUID().toString().also { prefs.edit().putString("device",it).apply() }
        val agent = "ProMax/0.1.0 (Android " + Build.VERSION.RELEASE + ")"
        val req = Request.Builder().url("wss://api.oneme.ru/websocket").header("Origin","https://web.max.ru").header("User-Agent",agent).build()
        socket = http.newWebSocket(req,listener)
        val display = app.resources.displayMetrics
        val profile = fields("deviceType" to "WEB","pushDeviceType" to "WEBPUSH","locale" to "ru","deviceLocale" to "ru",
            "osVersion" to "Android","deviceName" to "ProMax Android","headerUserAgent" to agent,"isPwa" to false,
            "appVersion" to "26.9.6","screen" to "${display.heightPixels}x${display.widthPixels} ${display.density}x","timezone" to TimeZone.getDefault().id)
        request(6,fields("deviceId" to device,"userAgent" to profile))
    }

    fun clear() {
        if (busy) return
        close()
        try { vault.save("{}") } catch (_:Exception) { issue = "Не удалось удалить ключ сессии."; return }
        challenge = ""; self = 0; names = emptyMap(); rooms = emptyMap()
        history.clear(); exhausted.clear(); notifications.cancelAll()
        issue = null; incoming = false; stage = Stage.PHONE
    }

    fun authenticate(value:String) {
        if (busy) return
        busy = true
        issue = null
        viewModelScope.launch {
            try {
                when (stage) {
                    Stage.PHONE,Stage.OFFLINE,Stage.READY -> {
                        val saved = withContext(Dispatchers.IO) { JSONObject(vault.read()).optString("token") }
                        if (saved.isBlank() && value.isBlank()) { stage = Stage.PHONE; return@launch }
                        val phone = value.filter { it in '0'..'9' }
                        if (saved.isBlank() && phone.length !in 7..15) { issue = "Проверьте номер с кодом страны."; return@launch }
                        connect()
                        if (saved.isNotBlank()) login(saved)
                        else {
                            challenge = request(17,fields("phone" to "+$phone","type" to "START_AUTH","language" to "ru")).getString("token")
                            check(challenge.isNotEmpty())
                            stage = Stage.CODE
                        }
                    }
                    Stage.CODE, Stage.PASSWORD -> {
                        val response = if (stage == Stage.CODE) request(18,fields("token" to challenge,"verifyCode" to value,"authTokenType" to "CHECK_CODE"))
                            else request(115,fields("trackId" to challenge,"password" to value))
                        val track = response.optJSONObject("passwordChallenge")?.optString("trackId")
                        if (!track.isNullOrBlank()) {
                            challenge = track
                            stage = Stage.PASSWORD
                        } else {
                            challenge = ""
                            login(response.getJSONObject("tokenAttrs").getJSONObject("LOGIN").getString("token"))
                        }
                    }
                    Stage.SYNC -> Unit
                }
            } catch (_:Exception) {
                if (stage == Stage.SYNC || stage == Stage.READY) stage = Stage.OFFLINE
                issue = if (stage == Stage.CODE || stage == Stage.PASSWORD) "Не удалось подтвердить вход. Проверьте данные." else "Ошибка подключения или синхронизации MAX."
            } finally { busy = false }
        }
    }

    private suspend fun login(token:String) {
        stage = Stage.SYNC
        val response = request(19,fields("token" to token,"interactive" to true,"chatsSync" to -1,"contactsSync" to -1,"presenceSync" to -1))
        self = response.getJSONObject("profile").getJSONObject("contact").getLong("id")
        check(self != 0L)
        val updated = (response.opt("token") as? String)?.takeIf { it.isNotBlank() } ?: token
        val current = generation
        withContext(Dispatchers.IO) { vault.save(fields("token" to updated).toString()) }
        check(generation == current)
        names = emptyMap(); rooms = emptyMap(); history.clear(); exhausted.clear()
        applyPage(response)
        var marker = response.optLong("chatMarker")
        val seen = mutableSetOf<Long>()
        while (marker > 0) {
            check(seen.size < 200 && seen.add(marker))
            val page = request(53,fields("marker" to marker,"count" to 50))
            if (page.getJSONArray("chats").length() == 0) break
            applyPage(page)
            marker = page.optLong("marker")
        }
        stage = Stage.READY
    }

    private fun applyPage(page:JSONObject) {
        val people = names.toMutableMap()
        for (person in page.optJSONArray("contacts").objects()) {
            val labels = person.optJSONArray("names").objects()
            val name = labels.find { it.optString("type") == "ONEME" } ?: labels.firstOrNull() ?: continue
            people[person.optLong("id")] = name.optString("name").ifBlank { (name.optString("firstName")+" "+name.optString("lastName")).trim() }
        }
        names = people
        val result = rooms.toMutableMap()
        for (item in page.optJSONArray("chats").objects()) {
            if (!item.has("id")) continue
            val id = item.optLong("id")
            val other = item.optJSONObject("participants")?.keys()?.asSequence()?.mapNotNull { it.toLongOrNull() }?.firstOrNull { it != self }
            val title = (item.opt("title") as? String)?.takeIf { it.isNotBlank() } ?: people[other]?.takeIf { it.isNotBlank() } ?: "Чат $id"
            val last = item.optJSONObject("lastMessage")
            val time = last?.optLong("time") ?: 0L
            if ((result[id]?.time ?: 0L) <= time) result[id] = Room(id,title,last?.optString("text").orEmpty(),time,item.optBoolean("muted"))
        }
        rooms = result
    }

    private fun line(item:JSONObject):Line? {
        if (item.isNull("id") || item.isNull("time")) return null
        return Line(item.optString("id"),item.optLong("sender"),item.optLong("time"),item.optString("text").ifBlank { "Вложение или событие" })
    }

    private fun merge(id:Long, rows:List<Line>) {
        val updated = (history[id].orEmpty()+rows).associateBy { it.id }.values.sortedWith(compareBy({ it.time },{ it.id }))
        history[id] = updated
        val last = updated.lastOrNull() ?: return
        val room = rooms[id] ?: Room(id,"Чат $id","",0,false)
        if (last.time >= room.time) rooms = rooms + (id to room.copy(preview = last.text,time = last.time))
    }

    fun load(id:Long,older:Boolean = false) {
        if (stage != Stage.READY || fetching[id] == true) return
        val current = generation
        fetching[id] = true
        viewModelScope.launch {
            try {
                val from = if (older) history[id]?.firstOrNull()?.time ?: System.currentTimeMillis() else System.currentTimeMillis()+60000
                val result = request(49,fields("chatId" to id,"from" to from,"backward" to 50,"forward" to 0,"getMessages" to true))
                if (generation != current) return@launch
                val batch = result.getJSONArray("messages").objects().mapNotNull { line(it) }
                if (batch.size < 50 || (older && batch.none { it.time < from })) exhausted[id] = true
                merge(id,batch)
            } catch (_:Exception) { if (generation == current) issue = "Не удалось загрузить историю." }
            finally { if (generation == current) fetching.remove(id) }
        }
    }

    suspend fun send(id:Long,text:String):Boolean {
        if (stage != Stage.READY || !rooms.containsKey(id) || text.isBlank()) return false
        val current = generation
        return try {
            val body = fields("cid" to -Random.nextLong(1,Long.MAX_VALUE/2),"text" to text,"attaches" to JSONArray())
            val result = request(64,fields("chatId" to id,"message" to body,"notify" to true))
            if (generation != current) return false
            val item = line(result.optJSONObject("message") ?: result)
            if (item != null) merge(id,listOf(item)) else load(id)
            true
        } catch (_:Exception) { issue = "Отправка не подтверждена. Проверьте историю перед повтором."; false }
    }

    private fun event(frame:MaxFrame) {
        if (stage != Stage.READY && stage != Stage.SYNC) return
        val f = frame.fields
        when(frame.op) {
            135 -> f.optJSONObject("chat")?.let { applyPage(fields("chats" to JSONArray().put(it))) }
            137 -> { incoming = true; notifyUser("Входящий звонок MAX",137) }
            128 -> {
                if (f.isNull("chatId")) return
                val id = f.optLong("chatId")
                val item = line(f.optJSONObject("message") ?: return) ?: return
                if (item.sender != self && rooms[id]?.muted != true && history[id]?.none { it.id == item.id } != false)
                    notifyUser("Новое сообщение MAX",id.hashCode())
                merge(id,listOf(item))
            }
        }
    }

    private fun notifyUser(text:String,id:Int) {
        if (!alerts || !notifications.areNotificationsEnabled()) return
        val open = PendingIntent.getActivity(app,0,Intent(app,MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(app,"max-events").setSmallIcon(android.R.drawable.sym_action_chat)
            .setContentTitle("ProMax").setContentText(text).setContentIntent(open).setAutoCancel(true).build()
        try { notifications.notify(id,notification) } catch (_:SecurityException) { changeAlerts(false) }
    }
}
