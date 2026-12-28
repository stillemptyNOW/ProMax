package io.github.stillemptynow.promax

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.os.SystemClock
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

internal data class CallRecord(val peer:Long,val status:String,val time:Long)
internal data class Line(val id:String,val sender:Long,val time:Long,val text:String,val quote:String?,val editable:Boolean,val spans:JSONArray,val fire:Long,
                         val confirmed:ReceiptScope? = null,
                         val strictRegularPayload:Boolean = false,
                         val deleteProof:ReceiptScope? = null,
                         val unavailableReply:Boolean = false,
                         val displayScope:ReceiptScope? = null,
                         val replyReference:MessageReplyReference? = null,
                         val quoteSender:Long? = null)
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
    private var foreground = false
    private val badgePolicy = ProMaxBadgePolicy(SystemClock::elapsedRealtime)
    private var badgeRevision by mutableIntStateOf(0)
    private var badgeAccountPolicy:AccountScopePolicy? = null
    val syntheticBadgeDemo get() = offlineUi?.badgeFixture == true
    private fun badgeOnline() = foreground && stage==Stage.READY && !busy && self>0L && (syntheticBadgeDemo || (offlineUi==null && verifiedGeneration==generation))
    fun badgeDisplay():ProMaxBadgePolicy.Display {
        @Suppress("UNUSED_VARIABLE") val revision=badgeRevision
        return badgePolicy.display(badgeOnline())
    }
    fun badgeConsent(enabled:Boolean) {
        if (!badgeOnline()) { badgePolicy.revoke(); badgeRevision++; return }
        badgePolicy.consent(enabled); badgeRevision++
    }
    // Only the isolated fixtures APK can exercise the fictional authorized response path.
    fun badgeFixtureConfirm() {
        if (!syntheticBadgeDemo || !badgeOnline()) return
        val own="pm_"+"1".repeat(32)
        val related="pm_"+"2".repeat(32)
        badgePolicy.begin(ProMaxBadgePolicy.Action.AUTH)?.let { check(badgePolicy.acceptedSession(it,own,"A".repeat(43),900,"promax.badge.v1")) } ?: return
        badgePolicy.begin(ProMaxBadgePolicy.Action.CONSENT)?.let { check(badgePolicy.acceptedConsent(it)) }
        badgePolicy.begin(ProMaxBadgePolicy.Action.LOOKUP,related)?.let { check(badgePolicy.acceptedLookup(it,related,"promax-fox","white",false,30)) }
        badgeRevision++
    }
    private var offlineWindow by mutableStateOf<DisconnectHistory?>(null)
    var offlineAvailable by mutableStateOf(false)
        private set
    fun foreground(value: Boolean) {
        foreground = value
        if (!value) {
            revokeChatAccess()
            badgePolicy.revoke(); badgeRevision++
            discardOffline()
        }
    }

    fun discardOffline() {
        offlineWindow?.revoke()
        offlineWindow = null
        offlineAvailable = false
    }

    suspend fun readOffline(): CachedHistorySnapshot? {
        val window = offlineWindow ?: return null
        val owner = self
        val current = generation
        fun valid() = foreground && stage == Stage.OFFLINE && !busy && self == owner &&
            current == generation && offlineWindow === window && offlineAvailable
        if (!valid()) return null
        val result = withContext(Dispatchers.Default) { runCatching { window.read(owner,current) }.getOrNull() }
        return result?.takeIf { valid() }
    }

    private var opened by mutableStateOf<Long?>(null)
    var chatRoute by mutableStateOf<ChatRoute?>(null)
        private set
    var lockedChats by mutableStateOf<Set<Long>?>(null)
        private set
    var privacySaving by mutableStateOf(false)
        private set
    private var grant by mutableStateOf<ChatRoute?>(null)
    private var privacyWrite: Job? = null
    var openRoom: Long?
        get() = opened
        set(value) {
            revokeChatAccess()
            opened = value
            chatRoute = value?.let { routeScope(it) }?.let(::ChatRoute)
        }

    fun revokeChatAccess() { grant = null }
    fun locked(id: Long) = liveAccounts && lockedChats?.contains(id) != false
    fun mayEnter(id: Long): Boolean {
        if (!liveAccounts) return true
        val route = chatRoute ?: return false
        return route.scope == routeScope(id) && (!locked(id) || grant === route)
    }
    fun admit(route: ChatRoute, gate: ChatUnlockGate) {
        if (chatRoute === route && routeScope(route.scope.chat) == route.scope &&
            gate.mayDisplay(route)) grant = route
    }
    fun commitProtection(route: ChatRoute, gate: ChatUnlockGate) {
        val prior = lockedChats ?: return
        val scope = route.scope
        if (privacySaving || chatRoute !== route || routeScope(scope.chat) != scope) return
        val next = gate.takeSettings(route) ?: return
        if (next != (if (scope.chat in prior) prior - scope.chat else prior + scope.chat)) return
        privacySaving = true
        lockedChats = null
        openRoom = null
        privacyWrite = viewModelScope.launch {
            val result = runCatching {
                withContext(Dispatchers.IO) {
                    ChatPrivacyFile.access(app,scope.owner) { store ->
                        store.replace(prior,next) { generation == scope.generation }
                        store.load()
                    }
                }
            }
            if (generation == scope.generation && self == scope.owner) {
                privacySaving = false
                lockedChats = result.getOrNull()
                if (lockedChats == null) issue = "Не удалось проверить защиту чатов. Повторите синхронизацию."
            }
        }
    }
    var calls by mutableStateOf<List<CallRecord>>(emptyList())
    private var callsLoad by mutableStateOf(CallLoadGate())
    val callsBusy: Boolean get() = callsLoad.busy
    var callError by mutableStateOf(false)
    private val readMarks = ReadReceiptGate()
    private val deletions = AndroidDeletionLedger()
    private val historyBefore = mutableMapOf<Long,Long>()
    private var deletionRevision by mutableIntStateOf(0)
    private val sendGate = AndroidSendGate()
    private var sendRevision by mutableIntStateOf(0)
    private val receiptSettingsFailures = mutableSetOf<Long>()
    var antiRead by mutableStateOf(true)
        private set
    private var recovery:Job? = null
    private val vault = Vault(app, "session")
    private val sessions by lazy {
        AccountSessions(vault::read, vault::save,
            { slot -> SessionResumeBarrier(app.noBackupFilesDir.toPath().resolve("max-$slot.resume-denied")) },
            { slot, create -> vaultKey("ProMax.Account.v1.$slot", create) })
    }
    var choices by mutableStateOf<List<AccountSessions.Choice>>(emptyList())
        private set
    private var selected: AccountSessions.Choice? = null
    private var verifiedGeneration: Int? = null
    var removalPending by mutableStateOf(false)
        private set
    val liveAccounts get() = offlineUi == null
    private val prefs = app.getSharedPreferences("max",0)
    private var challenge = ""
    private val http = OkHttpClient.Builder().connectTimeout(15,TimeUnit.SECONDS)
        .pingInterval(30,TimeUnit.SECONDS).followRedirects(false).followSslRedirects(false).build()
    private var socket: WebSocket? = null
    private var sequence = 0
    var model by mutableStateOf(prefs.getString("profile",null) ?: "Без подмены")
        private set
    fun chooseModel(name:String) {
        if (stage != Stage.PHONE || busy) return
        model = name
        prefs.edit().putString("profile",name).apply()
    }

    suspend fun conference():String {
        check(stage == Stage.READY)
        val current = generation
        val id = UUID.randomUUID().toString()
        val result = request(76,fields("conversationId" to id))
        check(generation == current)
        val raw = result.optString("joinLink").ifEmpty {
            request(84,fields("conversationId" to result.optString("conversationId",id))).getString("joinLink")
        }
        check(generation == current && raw.matches(Regex("(?:https://max[.]ru/)?(?:joincall/)?[a-zA-Z0-9_-]{1,512}")))
        return "https://max.ru/joincall/" + raw.substringAfterLast('/')
    }

    @Volatile private var generation = 0
    var folders by mutableStateOf<ChatFolders?>(null)
        private set
    private val pending = mutableMapOf<Int,Pair<Int,CompletableDeferred<JSONObject>>>()
    private val notifications = app.getSystemService(NotificationManager::class.java)
    var alerts by mutableStateOf(false)
        private set

    fun changeAlerts(enabled:Boolean) {
        val service = Intent(app,MessageService::class.java)
        if (enabled) {
            if (stage != Stage.READY) { issue = "Сначала войдите в MAX."; return }
            try { app.startForegroundService(service) } catch (_:Exception) {
                issue = "Android не разрешил фоновую синхронизацию."; return
            }
        } else {
            recovery?.cancel()
            app.stopService(service)
            notifications.cancelAll()
        }
        if (self > 0) prefs.edit().putBoolean("alerts.$self",enabled).apply()
        alerts = enabled
    }

    private val offlineUi = (app as? OfflineUiSnapshotSource)?.uiSnapshot
    val designPreview: OfflineUiDesignPreview? = if (offlineUi != null) (app as? OfflineUiSnapshotSource)?.designPreview else null

    init {
        val snapshot = offlineUi
        if (snapshot != null) {
            stage = snapshot.stage
            self = snapshot.viewer
            names = snapshot.names
            rooms = snapshot.rooms.associateBy { it.id }
            history.putAll(snapshot.history)
            snapshot.history.keys.forEach { exhausted[it] = true }
            openRoom = snapshot.openRoom
            incoming = snapshot.incoming
            calls = snapshot.calls
            if (snapshot.badgeFixture) {
                check(stage==Stage.READY && self>0L)
                val policy=AccountScopePolicy(emptySet())
                val attempt=checkNotNull(policy.begin(AccountScopePolicy.LoginKind.Add))
                val verified=checkNotNull(policy.validate(attempt,self))
                badgePolicy.bind(policy,checkNotNull(policy.activate(verified,self)))
                badgeAccountPolicy=policy
            }
            snapshot.folderFixture?.let { fixture ->
                check(stage == Stage.READY && self > 0L)
                val session = fixture.open(self,generation,rooms.keys)
                folders = session
                viewModelScope.launch { session.loadArchive(); session.refresh() }
            }
        } else {
            notifications.createNotificationChannel(NotificationChannel("max-events","События MAX",NotificationManager.IMPORTANCE_HIGH))
            busy = true
            viewModelScope.launch {
                try { loadChoices() } finally { busy = false }
            }
        }
    }

    private fun close() {
        badgeAccountPolicy?.deactivate(); badgeAccountPolicy=null; badgePolicy.clear(); badgeRevision++
        discardOffline()
        sendGate.disconnect(generation)
        sendRevision++
        generation++
        grant = null
        chatRoute = null
        lockedChats = null
        privacySaving = false
        opened = null
        verifiedGeneration = null
        folders?.close()
        folders = null
        callsLoad = callsLoad.reset()
        readMarks.reset()
        deletions.disconnect()
        historyBefore.clear()
        deletionRevision++
        antiRead = true
        socket?.cancel()
        socket = null
        val abandoned = pending.values.toList()
        pending.clear()
        abandoned.forEach { it.second.completeExceptionally(IllegalStateException()) }
        fetching.clear()
    }

    override fun onCleared() {
        close()
        http.connectionPool.evictAll()
        super.onCleared()
    }

    fun resumeSync() {
        if (busy) return
        if (stage == Stage.OFFLINE && self != 0L) authenticate("")

    }

    private fun scheduleRetry() {
        if (!alerts || self == 0L || recovery?.isActive == true) return
        recovery = viewModelScope.launch {
            var wait = 5000L
            while (alerts && stage == Stage.OFFLINE) {
                delay(wait)
                if (alerts && !busy && stage == Stage.OFFLINE) authenticate("")
                wait = minOf(wait * 2,120000L)
            }
        }
    }

    private fun lost(ws:WebSocket) {
        if (ws !== socket) return
        val snapshot = openRoom?.takeIf { foreground && !privacySaving }?.let { id ->
            val scope = currentSendScope(id) ?: return@let null
            val room = rooms[id] ?: return@let null
            val foldersState = folders?.state?.value?.takeUnless { it.saving || it.archiveError }
            disconnectSnapshot(scope,room,visibleMessages(id,history[id].orEmpty()),lockedChats,
                foldersState?.archived,System.currentTimeMillis())
        }
        close()
        stage = Stage.OFFLINE
        history.clear()
        rooms = emptyMap()
        if (snapshot != null) {
            val window = DisconnectHistory(self,generation)
            offlineWindow = window
            viewModelScope.launch {
                val saved = withContext(Dispatchers.Default) { runCatching { window.save(snapshot) }.isSuccess }
                if (offlineWindow === window && stage == Stage.OFFLINE && foreground && saved)
                    offlineAvailable = true
                else window.revoke()
            }
        }
        scheduleRetry()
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
                    if (request.first != frame.op || frame.cmd != 1 || frame.fields.hasWireError())
                        request.second.completeExceptionally(IllegalStateException())
                    else request.second.complete(frame.fields)
                }
            }
        }
    }

    private suspend fun request(op:Int, body:JSONObject, onQueued:(() -> Unit)? = null):JSONObject {
        val channel = checkNotNull(socket)
        if (sequence >= 65535) { lost(channel); error("Reconnect") }
        val id = ++sequence
        val response = CompletableDeferred<JSONObject>()
        pending[id] = op to response
        try {
            val packet=MaxWire.packet(op,id,body).toByteString()
            currentCoroutineContext().ensureActive()
            check(channel.send(packet))
            // OkHttp accepted the packet into the current socket queue. A
            // subsequent timeout/disconnect is uncertain, not a local cancel.
            onQueued?.invoke()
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
        if (model == "iPhone Duo" || model == "iPhone 15 Pro") {
            profile.put("deviceName",model).put("osVersion","iOS")
                .put("screen",if (model == "iPhone Duo") "626x890 3.0x" else "852x393 3.0x")
        }
        request(6,fields("deviceId" to device,"userAgent" to profile))
    }

    private fun hideAccount() {
        close()
        deletions.forget()
        deletionRevision++
        // Never allow a storage failure to keep the previous account on screen.
        stage = Stage.PHONE; self = 0; openRoom = null; challenge = ""
        names = emptyMap(); rooms = emptyMap(); history.clear(); exhausted.clear()
        calls = emptyList(); callsLoad = callsLoad.reset(); callError = false; incoming = false; issue = null
        recovery?.cancel()
        if (offlineUi != null) return // Isolated fixture: no disk, service or notifications.
        alerts = false
        runCatching { changeAlerts(false) }
        selected = null
        choices = emptyList()
    }

    var registryUnavailable by mutableStateOf(false)
        private set

    private suspend fun loadChoices() {
        registryUnavailable = false
        try { choices = withContext(Dispatchers.IO) { sessions.choices() } }
        catch (_: Exception) { registryUnavailable = true }
    }

    fun chooseAccount() {
        if (busy || offlineUi != null || removalPending) return
        hideAccount()
        busy = true
        viewModelScope.launch {
            try { loadChoices() } finally { busy = false }
        }
    }

    fun clear(choice: AccountSessions.Choice? = null) {
        if (busy) return
        if (choice != null && (stage != Stage.PHONE || choice !in choices || selected != null)) return
        val target = selected ?: choice
        hideAccount()
        if (offlineUi != null) return
        if (target == null) { chooseAccount(); return }
        selected = target
        removalPending = true
        busy = true
        viewModelScope.launch {
            try {
                val result = try { withContext(Dispatchers.IO) { sessions.forget(target) } }
                    catch (_: Exception) { SessionLogoutGate.Result.NOT_DURABLE }
                when (result) {
                    SessionLogoutGate.Result.ERASED -> {
                        removalPending = false
                        selected = null
                        target.owner?.let { sendGate.forgetOwner(it); sendRevision++ }
                        loadChoices()
                    }
                    SessionLogoutGate.Result.BLOCKED_NOT_ERASED -> {
                        stage = Stage.OFFLINE
                        issue = "Запись заблокирована, но не удалена. Повтори удаление."
                    }
                    SessionLogoutGate.Result.NOT_DURABLE -> {
                        stage = Stage.OFFLINE
                        issue = "Не удалось заблокировать или удалить сессию. После перезапуска она может быть доступна. Повтори удаление."
                    }
                }
            } finally { busy = false }
        }
    }

    fun authenticate(value:String, choice: AccountSessions.Choice? = null) {
        if (offlineUi != null || busy || removalPending || registryUnavailable) return
        if (choice != null) {
            if (stage != Stage.PHONE || choice !in choices || self != 0L) return
            selected = choice
        }
        busy = true
        issue = null
        viewModelScope.launch {
            try {
                when (stage) {
                    Stage.PHONE,Stage.OFFLINE,Stage.READY -> {
                        val target = selected
                        if (target == null && value.isBlank()) { chooseAfterFailure(); return@launch }
                        val phone = value.filter { it in '0'..'9' }
                        if (target == null && phone.length !in 7..15) { issue = "Проверьте номер с кодом страны."; return@launch }
                        val login = withContext(Dispatchers.IO) { sessions.begin(target) }
                        connect()
                        if (login.token != null) login(login.token, login)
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
                            val fresh = response.getJSONObject("tokenAttrs").getJSONObject("LOGIN").opt("token") as String
                            check(fresh.isNotBlank())
                            val current = generation
                            val attempt = withContext(Dispatchers.IO) { sessions.begin(null) }
                            check(current == generation)
                            login(fresh, attempt)
                        }
                    }
                    Stage.SYNC -> Unit
                }
            } catch (_:Exception) {
                if ((stage != Stage.CODE && stage != Stage.PASSWORD) || challenge.isBlank()) {
                    if (self == 0L) chooseAfterFailure()
                    else { close(); stage = Stage.OFFLINE }
                }
                issue = if (stage == Stage.CODE || stage == Stage.PASSWORD) "Не удалось подтвердить вход. Проверьте данные." else "Ошибка подключения или синхронизации MAX."
            } finally { busy = false; if (stage == Stage.OFFLINE) scheduleRetry() }
        }
    }

    private suspend fun chooseAfterFailure() {
        hideAccount()
        loadChoices()
    }

    private suspend fun login(token:String, attempt:AccountSessions.Login) {
        stage = Stage.SYNC
        val current = generation
        val response = request(19,fields("token" to token,"interactive" to true,"chatsSync" to -1,"contactsSync" to -1,"presenceSync" to -1))
        val active = self
        val saved = withContext(Dispatchers.IO) {
            sessions.acceptLogin(attempt, response, token, active) { generation == current }
        }
        check(generation == current)
        val verifiedOwner = checkNotNull(saved.owner)
        if (self != verifiedOwner) {
            openRoom = null; calls = emptyList(); callsLoad = callsLoad.reset(); callError = false; incoming = false
        }
        selected = saved
        choices = emptyList()
        verifiedGeneration = current
        self = verifiedOwner
        badgeAccountPolicy=attempt.policy
        badgePolicy.bind(attempt.policy,checkNotNull(attempt.policy.activeScope))
        deletions.bind(verifiedOwner,current)
        deletionRevision++
        alerts = runCatching { prefs.getBoolean("alerts.$verifiedOwner",false) }.getOrDefault(false)
        antiRead = receiptSettingsFailures.contains(verifiedOwner) ||
            runCatching { prefs.getBoolean("antiRead.$verifiedOwner", false) }.getOrDefault(true)
        names = emptyMap(); rooms = emptyMap(); history.clear(); exhausted.clear()
        if (response.isNull("contacts")) {
            val contacts = runCatching { request(8,fields("contactsSync" to 0)) }.getOrNull()
            check(current == generation)
            if (contacts != null) applyPage(contacts)
        }
        applyPage(response)
        var marker = response.optLong("chatMarker")
        val seen = mutableSetOf<Long>()
        while (marker > 0) {
            check(seen.size < 200 && seen.add(marker))
            val page = request(53,fields("marker" to marker,"count" to 50))
            check(current == generation && !page.hasWireError())
            if (page.getJSONArray("chats").length() == 0) break
            applyPage(page)
            val next = page.optLong("marker")
            if (next == marker) break
            marker = next
        }
        privacyWrite?.join()
        val ids = withContext(Dispatchers.IO) {
            runCatching { ChatPrivacyFile.access(app,verifiedOwner) { it.load() } }.getOrNull()
        }
        check(current == generation && self == verifiedOwner)
        lockedChats = ids
        if (ids == null) issue = "Локальная защита недоступна. Содержимое чатов скрыто."
        stage = Stage.READY
        startFolders(verifiedOwner, current)
        if (alerts && !notifications.areNotificationsEnabled()) changeAlerts(false)
        else if (alerts) changeAlerts(true)
    }

    fun loadCalls() {
        if (offlineUi != null || callsBusy || stage != Stage.READY) return
        val current = generation
        callsLoad = callsLoad.start(current); callError = false
        viewModelScope.launch {
            try {
                val rows = request(79,JSONObject()).getJSONArray("history").objects()
                if (generation != current) return@launch
                calls = rows.mapNotNull { raw ->
                    val msg = raw.optJSONObject("message") ?: return@mapNotNull null
                    val attach = msg.optJSONArray("attaches").objects().find { it.optString("_type") == "CALL" } ?: return@mapNotNull null
                    val sender = msg.optLong("sender")
                    val outgoing = sender == self
                    val peer = if (outgoing) attach.optJSONArray("contactIds")?.optLong(0) ?: 0L else sender
                    val missed = attach.optLong("duration") == 0L || attach.optString("hangupType") in listOf("REJECTED","MISSED","CANCELED")
                    val status = if (outgoing) { if (missed) "Отменённый" else "Исходящий" } else if (missed) "Пропущенный" else "Входящий"
                    CallRecord(peer,status,msg.optLong("time"))
                }
            } catch (_:Exception) { if (current == generation) callError = true }
            finally { callsLoad = callsLoad.finish(current) }
        }
    }

    private fun applyPage(page:JSONObject, live:Boolean = false) {
        if (page.hasWireError()) return
        val people = names.toMutableMap()
        for (person in page.optJSONArray("contacts").objects()) {
            val labels = person.optJSONArray("names").objects()
            val name = labels.find { it.optString("type") == "ONEME" } ?: labels.firstOrNull() ?: continue
            people[person.optLong("id")] = name.optString("name").ifBlank { (name.optString("firstName")+" "+name.optString("lastName")).trim() }
        }
        names = people
        val result = rooms.toMutableMap()
        val updatedChats = mutableSetOf<Long>()
        val removedChats = mutableSetOf<Long>()
        for (item in page.optJSONArray("chats").objects()) {
            if (item.hasWireError()) continue
            val id = item.wireLong("id")?.takeIf { it!=0L } ?: continue
            if (!messageScopeMatches(item,id)) continue
            updatedChats.add(id)
            // Authenticated sync establishes a chat; an unsolicited live
            // deletion in an unknown chat does not create deletion knowledge.
            if ((!live || result.containsKey(id)) && regularMessageEnvelope(item,id)) {
                item.optJSONObject("lastMessage")?.let { row ->
                    AndroidDeletionWire.removedMessage(fields("chatId" to id,"message" to row),RemovalSource.SNAPSHOT)?.let { (_,ids) ->
                        if (deletions.observe(deleteScope(id),ids)) {
                            deletionRevision++
                            removedChats.add(id)
                        }
                    }
                }
            }
            // mergeRoom ignores removed/contradictory last rows. A different
            // confirmed preview survives; only affected/unknown IDs are hidden.
            result[id] = mergeRoom(result[id], item, people, self, live, generation)
        }
        rooms = result
        if (removedChats.isNotEmpty()) reconcileDeletedViews()
        else for (chat in updatedChats) repairDeletedPreview(chat)
    }

    fun delivery(chat: Long, row: Line): Delivery? {
        if (stage != Stage.READY || row.sender != self || row.fire != 0L || !canShowMessage(chat,row)) return null
        // The isolated screenshots variant can exercise the same strict proof
        // path using only the exact immutable synthetic rows it supplied.
        // No network access, fabricated live receipt or generation bypass.
        if (offlineUi != null && offlineUi.history[chat]?.any { it === row } != true) return null
        val room = rooms[chat] ?: return null
        return ReceiptScope(self, generation, chat).delivery(row.confirmed, row.time, room.receipt)
    }

    private fun line(item:JSONObject, scope:ReceiptScope, confirmed:ReceiptScope?=null,
                     kind:String="REGULAR"):Line? = AndroidMessageRows.parse(item,scope,confirmed,kind)

    private fun deleteScope(chat: Long) = DeleteScope(self,generation,chat)

    fun canShowMessage(chat: Long, row: Line): Boolean {
        @Suppress("UNUSED_VARIABLE") val observedRevision = deletionRevision
        return offlineUi != null || (row.displayScope==ReceiptScope(self,generation,chat) &&
            verifiedGeneration==generation && (row.fire>0L || deletions.visible(deleteScope(chat),deletionMessageId(row.id))))
    }

    fun canInteractMessage(chat:Long,row:Line):Boolean =
        currentSendScope(chat)?.let { it==row.displayScope && canShowMessage(chat,row) } == true

    fun visibleMessages(chat:Long, rows:List<Line>):List<Line> =
        rows.filter { canShowMessage(chat,it) }.map { row ->
            if (offlineUi != null) row
            else if (row.quote != null && row.replyReference?.chat?.let { it != chat && locked(it) } == true)
                row.copy(quote="Сообщение недоступно",quoteSender=null)
            else AndroidMessageRows.redactQuote(row,chat,rooms::containsKey) { target,id ->
                deletions.visible(deleteScope(target),id)
            }
        }

    private fun repairDeletedPreview(chat: Long) {
        val room = rooms[chat] ?: return
        if (deletions.visible(deleteScope(chat),room.previewMessageId)) return
        val last = history[chat]?.lastOrNull()
        rooms = rooms + (chat to room.copy(preview=last?.text.orEmpty(),time=last?.time ?: room.time,
            previewMessageId=deletionMessageId(last?.id)))
    }

    private fun reconcileDeletedViews() {
        if (offlineUi != null) return
        // Explicit cross-chat REPLY copies are also reconciled; independent
        // FORWARD content is never inferred to be a deleted original.
        for (chat in history.keys.toList()) {
            val current=history[chat].orEmpty()
            val visible=visibleMessages(chat,current)
            if (visible!=current) history[chat]=visible
        }
        for (chat in rooms.keys.toList()) repairDeletedPreview(chat)
        if (rooms.keys.any { deletions.isQuarantined(deleteScope(it)) }) {
            issue="История затронутого чата скрыта: достигнут предел событий удаления. Войдите заново для свежей истории."
        }
    }

    private fun observeDeleted(chat: Long, ids: Set<Long>) {
        if (rooms.containsKey(chat) && deletions.observe(deleteScope(chat),ids)) {
            deletionRevision++
            reconcileDeletedViews()
        }
    }

    private fun merge(id:Long, rows:List<Line>) {
        val merged = visibleMessages(id,history[id].orEmpty()).associateBy { it.id }.toMutableMap()
        for (row in visibleMessages(id,rows)) {
            val previous = merged[row.id]
            // Carry local SEND proof only for the exact unchanged ordinary
            // message on this verified connection, not other history rows.
            val carry = previous != null && previous.deleteProof != null && previous.deleteProof == row.confirmed &&
                previous.sender == row.sender && previous.time == row.time && previous.text == row.text &&
                row.strictRegularPayload
            merged[row.id] = if (row.deleteProof == null && carry) row.copy(deleteProof=previous?.deleteProof) else row
        }
        val updated = merged.values.sortedWith(compareBy({ it.time },{ it.id }))
        history[id] = updated
        val last = updated.lastOrNull()
        val room = rooms[id] ?: Room(id,"Чат $id","",0,false)
        if (last != null && last.time >= room.time) rooms = rooms + (id to room.copy(preview = last.text,time = last.time,
            previewMessageId=deletionMessageId(last.id)))
        repairDeletedPreview(id)
    }

    fun canDeleteOwn(chat: Long, row: Line): Boolean {
        @Suppress("UNUSED_VARIABLE") val observedRevision = deletionRevision
        if (offlineUi != null || stage != Stage.READY || busy || verifiedGeneration != generation || self <= 0 ||
            !mayEnter(chat) || openRoom != chat || row.sender != self || row.fire != 0L || !row.strictRegularPayload) return false
        val scope = ReceiptScope(self,generation,chat)
        val id = deletionMessageId(row.id) ?: return false
        return row.deleteProof == scope && row.confirmed == scope && rooms[chat]?.receipt?.scope == scope &&
            deletions.canRequest(deleteScope(chat),id)
    }

    fun currentDeleteScope(chat: Long): DeleteScope? {
        @Suppress("UNUSED_VARIABLE") val observedRevision = deletionRevision
        return deleteScope(chat).takeIf {
            offlineUi == null && stage == Stage.READY && !busy && self > 0L &&
            verifiedGeneration == generation && openRoom == chat && mayEnter(chat) && rooms.containsKey(chat)
        }
    }

    private fun eligibleOwnDeletionRows(chat: Long): Set<Long> =
        history[chat].orEmpty().filter { canDeleteOwn(chat,it) }.mapNotNull { deletionMessageId(it.id) }.toSet()

    fun prepareOwnDeletion(expected: DeleteScope, selected: Set<String>): DeleteConfirmation? {
        if (currentDeleteScope(expected.chat) != expected) return null
        return DeleteConfirmation.capture(expected,selected,eligibleOwnDeletionRows(expected.chat))
    }

    // Only the explicit UI confirm callback invokes this, with the original
    // account/generation/chat and current own rows revalidated before op66.
    suspend fun deleteOwn(confirmation: DeleteConfirmation, forEveryone: Boolean): DeleteResult? {
        val scope = confirmation.scope
        val chat = scope.chat
        if (currentDeleteScope(chat) != scope) return null
        val eligible = eligibleOwnDeletionRows(chat)
        if (!confirmation.matches(currentDeleteScope(chat),eligible)) return null
        val requested = confirmation.requested
        val payload = AndroidDeletionWire.request(chat,requested,forEveryone) ?: return null
        val ticket = deletions.begin(scope,requested,eligible) ?: return null
        val result = try {
            val ack = request(DELETE_MESSAGE_OPCODE,payload)
            deletions.finish(ticket,AndroidDeletionWire.confirmed(ack,chat,requested))
        } catch (_: TimeoutCancellationException) {
            deletions.finish(ticket,null)
        } catch (e: CancellationException) {
            deletions.finish(ticket,null)
            if (scope == deleteScope(chat)) { deletionRevision++; reconcileDeletedViews() }
            throw e
        } catch (_: Exception) {
            deletions.finish(ticket,null)
        }
        if (result != null && scope == deleteScope(chat)) {
            deletionRevision++
            reconcileDeletedViews()
        }
        return result
    }

    fun load(id:Long,older:Boolean = false) {
        if (offlineUi != null || stage != Stage.READY || fetching[id] == true ||
            !rooms.containsKey(id) || deletions.isQuarantined(deleteScope(id))) return
        val current = generation
        fetching[id] = true
        viewModelScope.launch {
            try {
                val from = if (older) historyBefore[id] ?: history[id]?.firstOrNull()?.time ?: System.currentTimeMillis() else System.currentTimeMillis()+60000
                val result = request(49,fields("chatId" to id,"from" to from,"backward" to 50,"forward" to 0,"getMessages" to true))
                if (generation != current) return@launch
                check(verifiedGeneration == current && regularMessageEnvelope(result,id) && rooms.containsKey(id))
                val scope = ReceiptScope(self, current, id)
                val received = result.getJSONArray("messages")
                val times=mutableListOf<Long>()
                var validCount=0
                val batch = received.objects().mapNotNull { row ->
                    if (!regularMessageEnvelope(row,id)) return@mapNotNull null
                    if (row.opt("status") == "REMOVED") {
                        val rowID=deletionMessageId(row.opt("id")) ?:return@mapNotNull null
                        if (!AndroidDeletionWire.removalWrapperMatches(result,id,rowID)) return@mapNotNull null
                        AndroidDeletionWire.removedMessage(fields("chatId" to id,"message" to row),RemovalSource.HISTORY)?.let { (_,ids) ->
                            observeDeleted(id,ids);validCount++
                            row.wireLong("time")?.takeIf { it in 1L..MAX_MESSAGE_TIME }?.let(times::add)
                        }
                        null
                    } else {
                        val rowID=deletionMessageId(row.opt("id")) ?:return@mapNotNull null
                        if (!regularRowWrapperMatches(result,id,rowID)) return@mapNotNull null
                        line(row,scope,scope.serverRow(row,result))?.also { validCount++;times.add(it.time) }
                    }
                }
                times.minOrNull()?.let { historyBefore[id] = minOf(historyBefore[id] ?: it,it) }
                // A malformed page cannot falsely certify exhausted history.
                if (validCount==received.length() && (received.length()<50 || (older && times.none { it<from }))) exhausted[id]=true
                merge(id,batch)
            } catch (_:Exception) { if (generation == current) issue = "Не удалось загрузить историю." }
            finally { if (generation == current) fetching.remove(id) }
        }
    }

    // This local opt-out belongs to the verified account, not to the app-wide
    // profile or the server's own receipt visibility settings.
    fun changeAntiRead(suppress: Boolean): Boolean {
        if (offlineUi != null || stage != Stage.READY || busy || self <= 0L) return false
        val owner = self
        if (suppress) antiRead = true
        val saved = runCatching { prefs.edit().putBoolean("antiRead.$owner", suppress).commit() }.getOrDefault(false)
        if (saved) {
            receiptSettingsFailures.remove(owner)
            antiRead = suppress
        } else {
            // Keep receipts disabled on a storage failure, including reconnects.
            receiptSettingsFailures.add(owner)
            antiRead = true
        }
        return saved
    }

    fun incomingTarget(chat:Long,row:Line):ScopedIncomingTarget? {
        val scope=currentSendScope(chat) ?:return null
        if (row.confirmed!=scope || !canShowMessage(chat,row)) return null
        return readReceiptTarget(scope.owner,chat,row.id,row.sender,row.time,row.fire)?.let { ScopedIncomingTarget(scope,it) }
    }

    suspend fun markVisible(reviewed:ScopedIncomingTarget,visible:()->Boolean) {
        val target=reviewed.target
        val expected=reviewed.scope
        fun permitted():Boolean {
            if (antiRead || currentSendScope(target.chat)!=expected ||
                target.owner!=expected.owner || target.chat!=expected.chat) return false
            val row=history[target.chat]?.firstOrNull { it.id==target.rowKey } ?:return false
            return incomingTarget(target.chat,row)==reviewed && visible()
        }
        try {
            readMarks.submit(target,expected.generation,::permitted) { read ->
                val response=request(CHAT_READ_OPCODE,JSONObject(read.wireFields()))
                regularRowWrapperMatches(response,expected.chat,read.messageId) &&
                    (!response.has("mark") || response.wireLong("mark")==read.mark) && sendConnectionMatches(expected)
            }
        } catch (e:CancellationException) {
            throw e
        } catch (_:Exception) {
            // No local acknowledgement: another genuine view can retry the mark.
        }
    }

    private fun startFolders(owner: Long, epoch: Int) {
        if (offlineUi != null) return
        val session = ChatFolders(owner, epoch, request = { op, body ->
            check(stage == Stage.READY && self == owner && generation == epoch)
            request(op, body)
        }, read = { key ->
            withContext(Dispatchers.IO) {
                synchronized(editsLock) {
                    check(generation == epoch)
                    val data = JSONObject(edits.read())
                    if (data.has(key)) data.get(key) as String else null
                }
            }
        }, write = { key, value ->
            withContext(Dispatchers.IO) {
                synchronized(editsLock) {
                    check(generation == epoch)
                    val data = JSONObject(edits.read()).put(key, value)
                    check(generation == epoch)
                    edits.save(data.toString())
                }
            }
        })
        folders = session
        viewModelScope.launch { session.loadArchive() }
        viewModelScope.launch { session.refresh() }
    }

    fun retryFolders(source: ChatFolders) {
        if (source !== folders || stage != Stage.READY) return
        if (source.state.value.archiveError) viewModelScope.launch { source.loadArchive() }
        if (source.state.value.failed) viewModelScope.launch { source.refresh() }
    }

    fun changeArchive(source: ChatFolders, ids: Set<Long>, archive: Boolean) {
        if (source !== folders || source.owner != self || source.generation != generation ||
            stage != Stage.READY || !rooms.keys.containsAll(ids)) return
        viewModelScope.launch { source.archive(ids, archive) }
    }

    private val edits = Vault(app,"edits")
    private val editsLock = Any()
    suspend fun localText(key:String):String? = withContext(Dispatchers.IO) {
        synchronized(editsLock) { JSONObject(edits.read()).optString(key).takeIf { it.isNotBlank() } }
    }
    suspend fun saveLocal(key:String,value:String?) = withContext(Dispatchers.IO) {
        synchronized(editsLock) {
            val store = JSONObject(edits.read())
            if (value == null) store.remove(key) else store.put(key,value)
            edits.save(store.toString())
        }
    }

    private fun profileReady():Boolean {
        @Suppress("UNUSED_VARIABLE") val observedRevision = deletionRevision
        return stage == Stage.READY && !busy && self > 0L &&
            (offlineUi != null || verifiedGeneration == generation)
    }

    private fun isolatedProfilePeer(peer:Long):Boolean =
        offlineUi == null || peer == self || peer in offlineUi.names || peer in offlineUi.contacts

    // A contact lookup with no known dialog is allowed, but an existing-chat
    // action must be bound to one exact verified DIALOG, not a display-only peer.
    fun captureProfile(peer:Long,fromChat:Long?=null):ContactProfileRoute? {
        if (!profileReady() || peer <= 0L || !isolatedProfilePeer(peer)) return null
        val isolated = offlineUi != null
        fun route(chat:Long?) = ContactProfileRoute(self,generation,peer,chat,isolated,fromChat!=null)
        if (fromChat != null) return route(fromChat).takeIf { profileRouteValid(it) }
        val match = rooms.values.singleOrNull { profileRouteValid(route(it.id)) }
        return route(match?.id).takeIf { profileRouteValid(it) }
    }

    fun profileRouteValid(route:ContactProfileRoute):Boolean =
        isolatedProfilePeer(route.peer) && route.accepts(self,generation,profileReady(),offlineUi!=null,
            route.chat?.let { rooms[it] },openRoom)

    fun profileChat(route:ContactProfileRoute):Long? = route.chat?.takeIf { profileRouteValid(route) }

    suspend fun contactMetadata(route:ContactProfileRoute):ContactMetadata? {
        check(profileRouteValid(route))
        val id=route.peer
        if (offlineUi != null) return offlineUi.contacts[id] ?: names[id]?.let { ContactMetadata(id,it,null) }
        val response = request(32, fields("contactIds" to JSONArray().put(id)))
        check(profileRouteValid(route))
        return ContactMetadata.exact(response,id)
    }

    suspend fun search(expected:ReceiptScope,term:String):List<Line> {
        val id=expected.chat
        check(currentSendScope(id)==expected && term.isNotBlank())
        val data=request(73,fields("chatId" to id,"query" to term,"count" to 50))
        check(currentSendScope(id)==expected && regularMessageEnvelope(data,id))
        val hits=data.getJSONArray("result").objects().mapNotNull { envelope ->
            if (!regularMessageEnvelope(envelope,id)) return@mapNotNull null
            val row=if (envelope.has("message")) envelope.optJSONObject("message") ?:return@mapNotNull null else envelope
            if (!regularMessageEnvelope(row,id)) return@mapNotNull null
            if (row.opt("status")=="REMOVED") {
                val rowID=deletionMessageId(row.opt("id")) ?:return@mapNotNull null
                if (!AndroidDeletionWire.removalWrapperMatches(data,id,rowID)) return@mapNotNull null
                val removal=if (envelope.has("message")) JSONObject(envelope.toString()).put("chatId",id)
                    else fields("chatId" to id,"message" to row)
                AndroidDeletionWire.removedMessage(removal,RemovalSource.SEARCH)?.let { (_,ids) -> observeDeleted(id,ids) }
                null
            } else {
                val rowID=deletionMessageId(row.opt("id")) ?:return@mapNotNull null
                if (!regularRowWrapperMatches(data,id,rowID) || !regularRowWrapperMatches(envelope,id,rowID)) return@mapNotNull null
                line(row,expected,expected.serverRow(row,envelope))
            }
        }
        // A later removal in the same page also filters earlier hits.
        return visibleMessages(id,hits).distinctBy { it.id }.sortedBy { it.time }
    }

    private fun actionScope(id:Long,item:Line):ReceiptScope? {
        val scope=currentSendScope(id) ?: return null
        return scope.takeIf { item.confirmed==it && item.displayScope==it && item.fire==0L &&
            deletionMessageId(item.id)!=null && canShowMessage(id,item) }
    }

    private fun actionAck(response:JSONObject,chat:Long,messageID:Long):Boolean {
        if (!regularRowWrapperMatches(response,chat,messageID)) return false
        if (!response.has("message")) return true
        val row=response.optJSONObject("message") ?:return false
        return regularRowWrapperMatches(row,chat,messageID) &&
            (!row.has("id") || deletionMessageId(row.opt("id"))==messageID)
    }

    suspend fun react(id:Long,item:Line,emoji:String?) {
        val scope=checkNotNull(actionScope(id,item))
        val messageID=checkNotNull(deletionMessageId(item.id))
        val body=fields("chatId" to id,"messageId" to messageID)
        if (emoji!=null) body.put("reaction",fields("reactionType" to "EMOJI","id" to emoji))
        val result=request(if (emoji==null) 179 else 178,body)
        check(actionScope(id,item)==scope && actionAck(result,id,messageID))
    }
    suspend fun edit(id:Long,item:Line,text:String) {
        val scope=checkNotNull(actionScope(id,item))
        check(item.sender==scope.owner && item.editable && text.isNotBlank())
        val messageID=checkNotNull(deletionMessageId(item.id))
        val response=request(67,fields("chatId" to id,"messageId" to messageID,"text" to text,"elements" to JSONArray()))
        check(actionScope(id,item)==scope && actionAck(response,id,messageID))
        val echoed=response.optJSONObject("message")
        if (echoed?.has("sender")==true) check(echoed.wireLong("sender")==scope.owner)
        if (echoed?.has("text")==true) check(echoed.opt("text")==text)
        merge(id,listOf(item.copy(text=text,deleteProof=null,strictRegularPayload=false)))
    }

    suspend fun delayed(expected:ReceiptScope):List<Line> {
        val id=expected.chat
        check(currentSendScope(id)==expected)
        val data=request(49,fields("chatId" to id,"itemType" to "DELAYED","from" to 1,"backward" to 150,
            "forward" to 0,"backwardTime" to 0,"forwardTime" to 0,"getChat" to false,"getMessages" to true,"interactive" to true))
        check(currentSendScope(id)==expected && messageScopeMatches(data,id) && messageKindMatches(data,"DELAYED"))
        // DELAYED rows may be omitted or removed independently. Never infer
        // a regular-message tombstone from this separate item type.
        return visibleMessages(id,data.getJSONArray("messages").objects().mapNotNull {
            line(it,expected,kind="DELAYED")
        }).sortedBy { it.fire }
    }

    private fun sendConnectionMatches(scope:ReceiptScope):Boolean =
        offlineUi == null && stage == Stage.READY && self > 0L && scope.owner == self &&
            scope.generation == generation && verifiedGeneration == generation && rooms.containsKey(scope.chat)

    fun currentSendScope(chat:Long):ReceiptScope? =
        routeScope(chat)?.takeIf { mayEnter(chat) }

    fun routeScope(chat:Long):ReceiptScope? =
        ReceiptScope(self,generation,chat).takeIf { sendConnectionMatches(it) && !busy && openRoom == chat }

    fun unconfirmedSend(scope:ReceiptScope):AndroidSendGate.Warning? {
        @Suppress("UNUSED_VARIABLE") val observedRevision = sendRevision
        return if (currentSendScope(scope.chat)==scope) sendGate.warning(scope) else null
    }

    fun releaseUnconfirmedSend(scope:ReceiptScope,warning:AndroidSendGate.Warning):Boolean {
        if (currentSendScope(scope.chat)!=scope || !sendGate.release(scope,warning)) return false
        sendRevision++
        issue=null
        return true
    }

    fun canReply(chat:Long,item:Line):Boolean {
        val scope=currentSendScope(chat) ?: return false
        return AndroidSendWire.replyEligible(scope,item,canShowMessage(chat,item))
    }

    fun reviewReply(chat:Long,item:Line):Line =
        if (canReply(chat,item)) item else AndroidSendWire.unavailableReply(item)

    suspend fun send(submission:AndroidTextSubmission):Boolean {
        val scope=submission.scope
        val id=scope.chat
        val text=submission.text
        val reply=submission.reply
        val fire=submission.fire
        if (currentSendScope(id)!=scope || text.isBlank()) return false
        if (reply!=null && !canReply(id,reply)) { issue="Запись ответа недоступна. Выберите другую или отмените ответ."; return false }
        if (fire != null && (fire !in 1L..MAX_MESSAGE_TIME || fire < System.currentTimeMillis()+10000)) {
            issue="Выберите время в будущем."
            return false
        }
        val content=MessageFormat.parse(text,submission.formatted)
        val cid=-Random.nextLong(1,Long.MAX_VALUE/2)
        val body=fields("cid" to cid,"text" to content.text,"elements" to content.spans,"attaches" to JSONArray())
        if (fire!=null) body.put("delayedAttributes",fields("timeToFire" to fire,"notifySender" to true))
        if (reply!=null) body.put("link",fields("type" to "REPLY","chatId" to id,"messageId" to checkNotNull(deletionMessageId(reply.id))))
        // Recheck the immutable tap scope and target immediately before the
        // actual UI-actor request. No suspension between validation and queue.
        if (currentSendScope(id)!=scope || (reply!=null && !canReply(id,reply))) return false
        val ticket=sendGate.claim(scope) ?: run {
            issue="Предыдущая отправка ещё не подтверждена. Проверьте историю."
            return false
        }
        sendRevision++
        var confirmed=false
        var queued=false
        return try {
            val result=request(64,fields("chatId" to id,"message" to body,"notify" to !submission.quiet)) {
                queued=true
                sendGate.queued(ticket)
            }
            // A correlated receipt can settle while the same authenticated
            // connection is open even if that conversation view was closed.
            if (!sendConnectionMatches(scope)) return false
            val row=AndroidSendWire.confirmedRow(scope,result,cid,fire)
            if (row==null) {
                if (fire==null) load(id)
                issue=if (fire==null) "Доставка не подтверждена. Проверьте историю перед повтором."
                    else "MAX не подтвердил точное время. Проверьте отложенные и историю перед повтором."
                return false
            }
            confirmed=true
            if (fire==null) {
                val item=checkNotNull(line(row,scope,scope))
                val eligible=AndroidDeletionWire.matchesOwnPlainSend(row,content.text,item.strictRegularPayload,
                    scope.owner==self && scope.generation==generation,rooms[id]?.receipt?.scope==scope,
                    reply==null && content.spans.length()==0)
                merge(id,listOf(if (eligible) item.copy(deleteProof=scope) else item))
            }
            true
        } catch (_:TimeoutCancellationException) {
            if (currentSendScope(id)==scope) issue="Отправка не подтверждена. Проверьте историю перед повтором."
            confirmed
        } catch (e:CancellationException) {
            throw e
        } catch (_:Exception) {
            if (currentSendScope(id)==scope) issue=when {
                confirmed -> "Сообщение подтверждено MAX, но историю не удалось обновить."
                queued -> "Отправка не подтверждена. Проверьте историю перед повтором."
                else -> "Отправка не началась."
            }
            confirmed
        } finally {
            sendGate.finish(ticket,confirmed)
            sendRevision++
        }
    }

    private fun event(frame:MaxFrame) {
        if (generation != verifiedGeneration || (stage != Stage.READY && stage != Stage.SYNC)) return
        val f = frame.fields
        when(frame.op) {
            130 -> rooms = rooms.withPeerMark(self, generation, frame)
            135 -> f.optJSONObject("chat")?.let { item ->
                val chat=item.wireLong("id")
                if (chat!=null && messageScopeMatches(f,chat)) applyPage(fields("chats" to JSONArray().put(item)),live=true)
            }
            277 -> if (FolderWire.invalidates(f)) folders?.let { current ->
                viewModelScope.launch { current.refresh(notification = true) }
            }
            137 -> { incoming = true; notifyUser("Входящий звонок MAX",137) }
            DELETE_MESSAGE_EVENT -> {
                val removal = AndroidDeletionWire.notification(f)
                if (removal != null) observeDeleted(removal.first,removal.second)
                else AndroidDeletionWire.oversizedNotification(f)?.let { chat ->
                    if (rooms.containsKey(chat) && deletions.requireResync(deleteScope(chat))) {
                        deletionRevision++; reconcileDeletedViews()
                    }
                }
            }
            128 -> {
                val id = f.wireLong("chatId")?.takeIf { it!=0L } ?: return
                val row = f.optJSONObject("message") ?: return
                if (!regularMessageEnvelope(f,id) || !regularMessageEnvelope(row,id)) return
                if (row.opt("status") == "REMOVED") {
                    AndroidDeletionWire.removedMessage(f,RemovalSource.NOTIFICATION)?.let { (chat,ids) -> observeDeleted(chat,ids) }
                    return
                }
                val rowID=deletionMessageId(row.opt("id")) ?:return
                if (!regularRowWrapperMatches(f,id,rowID)) return
                val scope=ReceiptScope(self,generation,id)
                val item=line(row,scope,scope.serverRow(row,f)) ?: return
                if (item.fire > System.currentTimeMillis() || !canShowMessage(id,item)) return
                if (item.confirmed!=null && item.sender>0L && item.sender != self &&
                    !locked(id) && rooms[id]?.muted != true && history[id]?.none { it.id == item.id } != false)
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
        try { notifications.notify("event",id,notification) } catch (_:SecurityException) { changeAlerts(false) }
    }
}
