package io.github.stillemptynow.promax

import android.content.Intent
import android.net.Uri
import android.graphics.Color as AndroidColor
import android.os.Build
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private val accent = ProMaxPalette.accent
private val pill = RoundedCornerShape(24.dp)

class MainActivity : ComponentActivity() {
    private val client get() = (application as ProMaxApplication).session

    private var privacyResumed = false
    private var privacyCover: FrameLayout? = null
    private var privacySecureFlagAdded = false
    private var privacyAccessibilityTarget: View? = null
    private var previousAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO

    override fun onResume() {
        super.onResume()
        privacyResumed = true
        revealIfForeground()
        client.resumeSync()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) revealIfForeground()
    }

    override fun onUserLeaveHint() {
        coverForBackground()
        super.onUserLeaveHint()
    }

    override fun onPause() {
        privacyResumed = false
        coverForBackground()
        super.onPause()
    }

    override fun onStop() {
        coverForBackground()
        super.onStop()
    }

    private fun coverForBackground() {
        // Android 13+ has a dedicated recents-snapshot API. On older Android,
        // additionally protect the inactive window with a temporary secure flag.
        // Never set the flag permanently: active screenshots stay available.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU &&
            (window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) == 0) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            privacySecureFlagAdded = true
        }

        val decor = window.decorView as? ViewGroup ?: return
        val shield = privacyCover ?: makePrivacyCover().also { privacyCover = it }
        if (shield.parent !== decor) {
            (shield.parent as? ViewGroup)?.removeView(shield)
            decor.addView(shield, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))
        }
        shield.bringToFront()
        shield.invalidate()

        if (privacyAccessibilityTarget == null) {
            findViewById<View>(android.R.id.content)?.let { content ->
                privacyAccessibilityTarget = content
                previousAccessibility = content.importantForAccessibility
                content.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
    }

    private fun revealIfForeground() {
        // onResume may run before the window actually returns to the user.
        if (!privacyResumed || !hasWindowFocus()) return
        privacyCover?.let { cover -> (cover.parent as? ViewGroup)?.removeView(cover) }
        privacyCover = null
        privacyAccessibilityTarget?.importantForAccessibility = previousAccessibility
        privacyAccessibilityTarget = null
        if (privacySecureFlagAdded) {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            privacySecureFlagAdded = false
        }
    }

    private fun makePrivacyCover() = FrameLayout(this).apply {
        setBackgroundColor(AndroidColor.BLACK)
        isClickable = true
        isFocusable = true
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        contentDescription = "Содержимое ProMax скрыто"

        val labels = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            addView(TextView(this@MainActivity).apply {
                text = "ProMax"
                textSize = 26f
                setTextColor(AndroidColor.WHITE)
                gravity = Gravity.CENTER
            })
            addView(TextView(this@MainActivity).apply {
                text = "Содержимое скрыто"
                textSize = 16f
                setTextColor(AndroidColor.LTGRAY)
                gravity = Gravity.CENTER
            })
        }
        addView(labels, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER
        ))
    }
    private val vault by lazy { Vault(applicationContext) }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        // Disable task-switcher snapshots without disabling foreground screenshots.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) setRecentsScreenshotEnabled(false)
        enableEdgeToEdge(statusBarStyle=SystemBarStyle.dark(AndroidColor.TRANSPARENT),navigationBarStyle=SystemBarStyle.dark(AndroidColor.BLACK))
        setContent {
            ProMaxTheme(NativeAppearance.dark) {
                Surface(Modifier.fillMaxSize(), color = Color.Black) { Home() }
            }
        }
    }

    private fun open(url: String, action: String = Intent.ACTION_VIEW) {
        runCatching { startActivity(Intent(action, Uri.parse(url))) }
            .onFailure { Toast.makeText(this, "Нет подходящего приложения", Toast.LENGTH_SHORT).show() }
    }

    @Composable private fun Home() {
        var raw by remember { mutableStateOf<String?>(null) }
        var error by remember { mutableStateOf(false) }
        var busy by remember { mutableStateOf(false) }
        val scope = rememberCoroutineScope()
        LaunchedEffect(Unit) {
            try { raw = withContext(Dispatchers.IO) { JSONObject(vault.read()).toString() } }
            catch (_: Exception) { error = true }
        }
        if (error) AlertDialog(onDismissRequest = { error = false }, title = { Text("Данные недоступны") },
            text = { Text("Не удалось открыть или сохранить записи. Проверьте свободное место и перезапустите приложение.") },
            confirmButton = { TextButton(onClick = { error = false }) { Text("Закрыть") } })
        val data = raw ?: return
        val root = remember(data) { JSONObject(data) }
        val appearance = NativeAppearance.restoreAndroid(root.optString("appearance","dark"))
        ProMaxTheme(appearance) {
        val panel = ProMaxPalette.panel(appearance)
        fun save(change: (JSONObject) -> Unit, done: () -> Unit = {}) {
            if (busy) return
            busy = true
            val next = JSONObject(data).apply(change).toString()
            scope.launch {
                try { withContext(Dispatchers.IO) { vault.save(next) }; raw = next; done() }
                catch (_: Exception) { error = true }
                finally { busy = false }
            }
        }
        var tab by remember { mutableIntStateOf(0) }
        var selectedProfile by remember(client.self) { mutableStateOf<Long?>(null) }
        var chat by remember { mutableStateOf("") }
        var query by remember { mutableStateOf("") }
        var draft by remember { mutableStateOf("") }
        var create by remember { mutableStateOf(false) }
        var confirm by remember { mutableStateOf(false) }
        var call by remember { mutableStateOf("") }
        var number by remember { mutableStateOf("") }
        val tabs = listOf("Чаты","Контакты","Звонки","Настройки")
        val symbols = listOf(Icons.Default.Email,Icons.Default.Person,Icons.Default.Call,Icons.Default.Settings)
        val chats = root.optJSONObject("chats") ?: JSONObject()
        val entries = chats.optJSONArray(chat) ?: JSONArray()
        fun leave() { chat = ""; query = ""; draft = ""; confirm = false }
        fun send() {
            if (draft.isBlank()) return
            save({ it.getJSONObject("chats").getJSONArray(chat).put(draft.trim()) }) { draft = ""; confirm = false }
        }
        BackHandler(chat.isNotEmpty() && !busy) { leave() }
        if (confirm || call.isNotEmpty()) {
            AlertDialog(onDismissRequest = { call = ""; confirm = false },
                title = { Text(if (confirm) "Первая запись в «$chat»" else "Позвонить?") },
                text = { Text(if (confirm) draft.take(160) else call) },
                confirmButton = { TextButton(enabled = !busy, onClick = {
                    if (confirm) send() else { open("tel:$call", Intent.ACTION_DIAL); call = "" }
                }) { Text(if (confirm) "Сохранить" else "Открыть телефон") } },
                dismissButton = { TextButton(onClick = { call = ""; confirm = false }) { Text("Отмена") } })
        }
        selectedProfile?.let { id ->
            val known = client.names[id] ?: if (id == client.self) "Мой профиль MAX" else null
            ContactProfileDialog(client,id,known,{ selectedProfile = null },{ roomID ->
                selectedProfile = null; client.openRoom = roomID; tab = 0; query = ""
            })
        }
        if (create) {
            var name by remember { mutableStateOf("") }
            AlertDialog(onDismissRequest = { create = false }, title = { Text("Локальный чат") },
                text = { TextField(name, { name = it }, label = { Text("Название") }) },
                confirmButton = { TextButton(enabled = !busy && name.isNotBlank() && !chats.has(name.trim()), onClick = {
                    val title = name.trim()
                    save({ it.put("chats", JSONObject(chats.toString()).put(title, JSONArray())) }) {
                        create = false; query = ""; chat = title
                    }
                }) { Text("Создать") } }, dismissButton = { TextButton(onClick = { create = false }) { Text("Отмена") } })
        }
        Column(Modifier.safeDrawingPadding().imePadding().padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            var local by remember { mutableStateOf(false) }
            if (client.stage != Stage.READY || (tab == 0 && !local)) {
                MaxScreen(client,root.optBoolean("first",true),root.optBoolean("greet")) { local = true }
            } else if (chat.isNotEmpty()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                    IconButton(onClick = { leave() }, enabled = !busy, modifier = Modifier.background(panel,CircleShape)) { Icon(Icons.Default.Close,"Назад") }
                    Column(Modifier.weight(1f,false).background(panel,pill).padding(horizontal = 20.dp, vertical = 7.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(chat, fontWeight = FontWeight.Bold,maxLines = 1)
                        Text("На устройстве",fontSize = 12.sp,color = Color.LightGray)
                    }
                    Image(painterResource(R.drawable.fox),null,Modifier.size(44.dp))
                }
                if (entries.length() > 0) Field(query, { query = it }, "Поиск по чату")
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    if (appearance != NativeAppearance.oled) Canvas(Modifier.matchParentSize()) {
                        repeat(120) { i -> drawCircle(Color.White.copy(alpha = 0.4f), (i%4+1)*0.6f,
                            androidx.compose.ui.geometry.Offset(size.width*((i*331)%997)/997f,size.height*((i*i*31)%991)/991f)) }
                    }
                    if (entries.length() == 0 && root.optBoolean("greet") && draft.isEmpty()) {
                        TextButton(onClick = { draft = "👋" }, modifier = Modifier.align(Alignment.Center)) { Text("👋",fontSize = 64.sp) }
                    }
                    LazyColumn(Modifier.fillMaxSize(),reverseLayout = true,horizontalAlignment = Alignment.End,verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        items((entries.length()-1 downTo 0).filter { entries.getString(it).contains(query,true) }) {
                            Text(entries.getString(it),Modifier.widthIn(max = 300.dp).background(Color(0xff484ac2),RoundedCornerShape(18.dp,18.dp,4.dp,18.dp)).padding(12.dp))
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TextField(draft,{ draft = it },enabled = !busy,modifier = Modifier.weight(1f),placeholder = { Text("Сообщение") },shape = pill,maxLines = 5,colors=proMaxComposerColors())
                    IconButton(enabled = !busy && draft.isNotBlank(),onClick = {
                        if (entries.length() == 0 && root.optBoolean("first",true)) confirm = true else send()
                    }) { Icon(Icons.Default.Send,"Сохранить") }
                }
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(if (tab == 0) "Заметки" else tabs[tab], Modifier.weight(1f), fontSize = 30.sp,fontWeight = FontWeight.Bold)
                    if (tab == 0) IconButton(onClick = { create = true }) { Icon(Icons.Default.Add,"Создать чат") }
                }
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState()),verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    when(tab) {
                        0 -> {
                            Field(query,{ query = it },"Поиск в записях")
                            TextButton(onClick = { local = false }) { Text("Вернуться в MAX") }
                            Text("Локальные записи сохраняются только здесь. Синхронизации с MAX нет.",color = Color.LightGray)
                            chats.keys().asSequence().filter { it.contains(query,true) || chats.getJSONArray(it).toString().contains(query,true) }.forEach { title ->
                                Row(Modifier.fillMaxWidth().background(panel,pill).clickable { chat = title; query = "" }.padding(16.dp)) {
                                    Icon(Icons.Default.Email,null,tint = accent)
                                    Spacer(Modifier.width(14.dp)); Text(title)
                                }
                            }
                            if (chats.length() == 0) TextButton(onClick = { create = true }) { Text("Создать первый чат") }
                        }
                        1,2 -> {
                            if (client.stage == Stage.READY && tab == 1) {
                                Text("Контакты MAX",fontWeight = FontWeight.Bold)
                                Field(query,{ query = it },"Имя или ID")
                                val searchedID = ContactMetadata.parseID(query)
                                if (searchedID != null) TextButton(onClick = { selectedProfile = searchedID }) { Text("Найти пользователя MAX по ID $searchedID") }
                                val contacts = client.names.filter { it.key != client.self && (it.value.contains(query,true) || it.key == searchedID) }.toList().sortedBy { it.second }
                                val byPeer = client.rooms.values.associateBy { it.peer }
                                contacts.forEach { (id,name) ->
                                    val room = byPeer[id]
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        TextButton(onClick = { selectedProfile = id },modifier = Modifier.weight(1f)) { Text(name) }
                                        if (room != null) IconButton(onClick = { client.openRoom = room.id; tab = 0; query = "" }) { Icon(Icons.Default.Email,"Открыть чат") }
                                    }
                                }
                            }
                            if (client.stage == Stage.READY && tab == 2) {
                                Text("Звонки MAX",fontWeight = FontWeight.Bold)
                                Conference(client) { open(it) }
                                LaunchedEffect(client.self) { client.loadCalls() }
                                if (client.callsBusy) CircularProgressIndicator()
                                else if (client.callError) TextButton(onClick = { client.loadCalls() }) { Text("Повторить загрузку") }
                                else if (client.calls.isEmpty()) Text("Нет звонков")
                                client.calls.forEach { item ->
                                    Column(Modifier.fillMaxWidth().background(panel,pill).padding(14.dp)) {
                                        Text(client.names[item.peer] ?: if (item.peer == 0L) "Групповой звонок" else "MAX " + item.peer,fontWeight = FontWeight.Bold)
                                        Text(item.status+" · "+java.text.DateFormat.getDateTimeInstance(3,3).format(java.util.Date(item.time)),color = Color.LightGray,fontSize = 13.sp)
                                    }
                                }
                            }
                            Text("Системный телефон",fontWeight = FontWeight.Bold)
                            Field(number,{ number = it.filter { ch -> ch in "0123456789+" }.take(16) },"Номер телефона")
                            val valid = number.matches(Regex("[+]?[0-9]{3,15}"))
                            Button(enabled = valid, onClick = { if (root.optBoolean("protect",true)) call = number else open("tel:$number",Intent.ACTION_DIAL) }) { Text("Позвонить") }
                            val contacts = root.optJSONArray("people") ?: JSONArray()
                            if (tab == 1) {
                                TextButton(enabled = valid && !busy && (0 until contacts.length()).none { contacts.getString(it)==number },onClick = {
                                    save({ it.put("people",JSONArray(contacts.toString()).put(number)) }) { number = "" }
                                }) { Text("Сохранить номер") }
                                repeat(contacts.length()) { i ->
                                    TextButton(onClick = { number = contacts.getString(i) }) { Text(contacts.getString(i)) }
                                }
                            }
                            Text("Звонки через системный телефон. Оператор может взимать плату.",color = Color.LightGray)
                        }
                        else -> {
                            Image(painterResource(R.drawable.fox),"ProMax",Modifier.size(100.dp).align(Alignment.CenterHorizontally))
                            Text("ProMax 0.1.0 Beta",fontSize = 22.sp,fontWeight = FontWeight.Bold)
                            if (client.self > 0) TextButton(onClick = { selectedProfile = client.self }) { Text("Мой профиль MAX · ID ${client.self}") }
                            for ((key,label) in listOf("greet" to "Приветственный стикер","first" to "Подтверждать первую запись","protect" to "Подтверждать звонки")) {
                                Row(Modifier.fillMaxWidth().background(panel,pill).padding(horizontal = 16.dp,vertical = 6.dp),verticalAlignment = Alignment.CenterVertically) {
                                    Text(label,Modifier.weight(1f))
                                    Switch(root.optBoolean(key,key!="greet"),{ enabled -> save({ it.put(key,enabled) }) }, enabled = !busy)
                                }
                            }
                            Text("Оформление",style=MaterialTheme.typography.titleMedium)
                            Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                                FilterChip(selected=appearance == NativeAppearance.dark,
                                    onClick={ save({ it.put("appearance",NativeAppearance.dark.name) }) },
                                    label={ Text("Тёмное") },enabled=!busy)
                                FilterChip(selected=appearance == NativeAppearance.oled,
                                    onClick={ save({ it.put("appearance",NativeAppearance.oled.name) }) },
                                    label={ Text("OLED Black") },enabled=!busy)
                            }
                            if (appearance == NativeAppearance.oled) {
                                Text("Фон приложения #000000. Цвет системной клавиатуры задаётся выбранной клавиатурой и настройками Android.",
                                    style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            NativeSettingsTransfer(
                                current = NativeSettingsPatch(
                                    showGreeting = root.optBoolean("greet",false),
                                    confirmFirst = root.optBoolean("first",true),
                                    confirmCalls = root.optBoolean("protect",true),
                                    appearance = appearance
                                ),
                                busy = busy,
                                onApply = { patch, done ->
                                    save({ values ->
                                        patch.showGreeting?.let { values.put("greet",it) }
                                        patch.confirmFirst?.let { values.put("first",it) }
                                        patch.confirmCalls?.let { values.put("protect",it) }
                                        patch.appearance?.takeIf { it in NativeAppearance.androidSupported }?.let { values.put("appearance",it.name) }
                                    }, done)
                                }
                            )
                            TextButton(onClick = { open("https://proma-x.xyz/") }) { Text("Сайт ProMax ↗") }
                        }
                    }
                }
            }
            if (client.stage == Stage.READY && chat.isEmpty() && client.openRoom == null) {
                Row(Modifier.fillMaxWidth().background(panel,CircleShape).padding(5.dp).selectableGroup()) {
                    tabs.forEachIndexed { index, label ->
                        Column(Modifier.weight(1f).heightIn(min=48.dp).background(if (tab==index) ProMaxPalette.selected(appearance) else Color.Transparent,CircleShape).selectable(selected=tab==index,role=Role.Tab,onClick={ tab = index; local = false; query = ""; client.openRoom = null }).padding(vertical = 8.dp),horizontalAlignment = Alignment.CenterHorizontally,verticalArrangement=Arrangement.Center) {
                            Icon(symbols[index],null,tint = if (index==tab) accent else Color.White)
                            Text(label,fontSize = 11.sp,maxLines = 1)
                        }
                    }
                }
            }
        }
        }
    }

    @Composable private fun Field(value: String, change: (String) -> Unit, hint: String) {
        OutlinedTextField(value, change, Modifier.fillMaxWidth(), placeholder = { Text(hint) },shape = pill,singleLine = true)
    }
}
