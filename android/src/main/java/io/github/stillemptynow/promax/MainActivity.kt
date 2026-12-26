package io.github.stillemptynow.promax

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private val panel = Color(0xff1d1d21)
private val accent = Color(0xffb0afff)
private val pill = RoundedCornerShape(24.dp)

class MainActivity : ComponentActivity() {
    private val client get() = (application as ProMaxApplication).session

    override fun onResume() {
        super.onResume()
        client.resumeSync()
    }
    private val vault by lazy { Vault(applicationContext) }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        enableEdgeToEdge()
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = accent, background = Color.Black, surface = panel)) {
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
                    Canvas(Modifier.matchParentSize()) {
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
                    TextField(draft,{ draft = it },enabled = !busy,modifier = Modifier.weight(1f),placeholder = { Text("Сообщение") },shape = pill,maxLines = 5)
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
                                Field(query,{ query = it },"Поиск контактов")
                                val contacts = client.names.filter { it.key != client.self && it.value.contains(query,true) }.toList().sortedBy { it.second }
                                val byPeer = client.rooms.values.associateBy { it.peer }
                                contacts.forEach { (id,name) ->
                                    val room = byPeer[id]
                                    TextButton(enabled = room != null,onClick = { client.openRoom = room?.id; tab = 0; query = "" }) { Text(name) }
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
                            for ((key,label) in listOf("greet" to "Приветственный стикер","first" to "Подтверждать первую запись","protect" to "Подтверждать звонки")) {
                                Row(Modifier.fillMaxWidth().background(panel,pill).padding(horizontal = 16.dp,vertical = 6.dp),verticalAlignment = Alignment.CenterVertically) {
                                    Text(label,Modifier.weight(1f))
                                    Switch(root.optBoolean(key,key!="greet"),{ enabled -> save({ it.put(key,enabled) }) }, enabled = !busy)
                                }
                            }
                            TextButton(onClick = { open("https://proma-x.xyz/") }) { Text("Сайт ProMax ↗") }
                        }
                    }
                }
            }
            if (client.stage == Stage.READY && chat.isEmpty() && client.openRoom == null) {
                Row(Modifier.fillMaxWidth().background(panel,CircleShape).padding(5.dp)) {
                    tabs.forEachIndexed { index, label ->
                        Column(Modifier.weight(1f).background(if (tab==index) Color(0xff363641) else Color.Transparent,CircleShape).clickable { tab = index; local = false; query = ""; client.openRoom = null }.padding(vertical = 8.dp),horizontalAlignment = Alignment.CenterHorizontally) {
                            Icon(symbols[index],null,tint = if (index==tab) accent else Color.White)
                            Text(label,fontSize = 11.sp,maxLines = 1)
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
