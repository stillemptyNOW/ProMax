package io.github.stillemptynow.promax

import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

@Composable internal fun ColumnScope.MaxScreen(client:MaxClient,protect:Boolean,greet:Boolean,local:()->Unit) {
    var value by remember(client.stage) { mutableStateOf("") }
    var selected by remember(client.self,client.stage) { mutableStateOf<Long?>(null) }
    var lookup by remember { mutableStateOf("") }
    var menu by remember { mutableStateOf(false) }
    var forget by remember { mutableStateOf(false) }
    val requestAlerts = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { client.changeAlerts(it) }
    if (client.issue != null || client.incoming) {
        fun dismiss() { if (client.issue != null) client.issue = null else client.incoming = false }
        AlertDialog(onDismissRequest = { dismiss() },title = { Text("ProMax") },
            text = { Text(client.issue ?: "Входящий звонок. Для ответа откройте приложение MAX.") },
            confirmButton = { TextButton(onClick = { dismiss() }) { Text("Закрыть") } })
    }
    if (forget) AlertDialog(onDismissRequest = { forget = false },title = { Text("Удалить локальную сессию?") },
        text = { Text("Для отзыва доступа завершите сеанс в разделе устройств MAX.") },
        confirmButton = { TextButton(onClick = { forget = false; client.clear(); lookup = ""; value = "" }) { Text("Удалить") } },
        dismissButton = { TextButton(onClick = { forget = false }) { Text("Отмена") } })
    val room = selected?.let { client.rooms[it] }
    if (room != null) {
        Conversation(client,room,protect,greet) { selected = null }
        return
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(if (client.stage==Stage.READY) "Чаты" else "ProMax",Modifier.weight(1f),fontSize = 32.sp,fontWeight = FontWeight.Bold)
        if (client.stage==Stage.READY) IconButton(enabled = !client.busy,onClick = { client.authenticate("") }) { Icon(Icons.Default.Refresh,"Синхронизация") }
        Box {
            IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert,"Меню") }
            DropdownMenu(expanded = menu,onDismissRequest = { menu = false }) {
                DropdownMenuItem(text = { Text("Локальные заметки") },onClick = { menu = false; local() })
                DropdownMenuItem(text = { Text(if (client.alerts) "Отключить оповещения" else "Оповещения при подключении") },onClick = {
                    menu = false
                    if (client.alerts) client.changeAlerts(false)
                    else if (Build.VERSION.SDK_INT >= 33) requestAlerts.launch(android.Manifest.permission.POST_NOTIFICATIONS)
                    else client.changeAlerts(true)
                })
                if (client.stage != Stage.PHONE) DropdownMenuItem(text = { Text("Удалить сессию") },enabled = !client.busy,onClick = { menu = false; forget = true })
            }
        }
    }
    if (client.stage != Stage.READY) {
        Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(14.dp),horizontalAlignment = Alignment.CenterHorizontally,verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Image(painterResource(R.drawable.fox),"ProMax",Modifier.size(116.dp))
            if (client.busy) {
                CircularProgressIndicator()
                Text(if (client.stage==Stage.SYNC) "Загрузка чатов…" else "Подключение…")
            } else if (client.stage==Stage.OFFLINE) {
                Button(onClick = { client.authenticate("") }) { Text("Повторить подключение") }
            } else {
                val phone = client.stage==Stage.PHONE
                val pass = client.stage==Stage.PASSWORD
                Text(if (phone) "Вход в MAX" else if (pass) "Пароль второго фактора" else "Код подтверждения",fontSize = 22.sp,fontWeight = FontWeight.Bold)
                OutlinedTextField(value,{ value = it },Modifier.fillMaxWidth(),singleLine = true,
                    shape = CircleShape,placeholder = { Text(if (phone) "+7 000 000-00-00" else if (pass) "Пароль" else "Код") },
                    keyboardOptions = KeyboardOptions(keyboardType = if (phone) KeyboardType.Phone else if (pass) KeyboardType.Password else KeyboardType.NumberPassword),
                    visualTransformation = if (phone) VisualTransformation.None else PasswordVisualTransformation())
                Button(enabled = value.isNotBlank(),onClick = { client.authenticate(value); value = "" }, modifier = Modifier.fillMaxWidth()) { Text(if (phone) "Получить код" else "Продолжить") }
                if (!phone) TextButton(onClick = { client.clear() }) { Text("Начать заново") }
                Text("Экспериментальный клиент. Данные входа отправляются напрямую в MAX. Сессия зашифрована на этом устройстве.",color = Color.LightGray,fontSize = 13.sp)
            }
        }
    } else {
        OutlinedTextField(lookup,{lookup = it},Modifier.fillMaxWidth(),shape = CircleShape,singleLine = true,placeholder = { Text("Чаты и последние сообщения") })
        val rooms = client.rooms.values.filter { it.title.contains(lookup,true) || it.preview.contains(lookup,true) }.sortedByDescending { it.time }
        LazyColumn(Modifier.weight(1f)) {
            if (rooms.isEmpty()) item { Text("Чаты не найдены",color = Color.LightGray) }
            items(rooms,key = { it.id }) { row ->
                Row(Modifier.fillMaxWidth().clickable { selected = row.id }.padding(vertical = 10.dp),verticalAlignment = Alignment.CenterVertically,horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.size(52.dp).background(Color(0xff5655d2),CircleShape),contentAlignment = Alignment.Center) { Text(row.title.take(1),fontWeight = FontWeight.Bold) }
                    Column(Modifier.weight(1f)) {
                        Text(row.title,fontWeight = FontWeight.Bold,maxLines = 1)
                        Text(row.preview,color = Color.LightGray,maxLines = 2,fontSize = 14.sp)
                    }
                }
            }
        }
    }
}

@Composable private fun ColumnScope.Conversation(client:MaxClient,room:Room,protect:Boolean,greet:Boolean,exit:()->Unit) {
    val scope = rememberCoroutineScope()
    var draft by remember(room.id) { mutableStateOf("") }
    var query by remember(room.id) { mutableStateOf("") }
    var searching by remember { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val rows = client.history[room.id].orEmpty()
    val bubble = RoundedCornerShape(21.dp)
    val panel = Color(0xff232326)
    val clock = remember { DateFormat.getTimeInstance(DateFormat.SHORT) }
    LaunchedEffect(room.id) { client.load(room.id) }
    BackHandler { if (searching) { searching = false; query = "" } else if (!sending) exit() }
    fun send() {
        if (sending) return
        confirm = false; sending = true
        scope.launch {
            if (client.send(room.id,draft.trim())) draft = ""
            sending = false
        }
    }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false },title = { Text("Отправить в «${room.title}»?") },
        text = { Text(draft.take(160)) },confirmButton = { TextButton(onClick = { send() }) { Text("Отправить") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Отмена") } })
    Row(Modifier.fillMaxWidth(),horizontalArrangement = Arrangement.spacedBy(10.dp),verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = exit,enabled = !sending,modifier = Modifier.background(panel,CircleShape)) { Icon(Icons.Default.ArrowBack,"Назад") }
        if (searching) OutlinedTextField(query,{query = it},Modifier.weight(1f),shape = CircleShape,singleLine = true,placeholder = { Text("Поиск по чату") })
        else Box(Modifier.weight(1f).background(panel,CircleShape).padding(12.dp),contentAlignment = Alignment.Center) { Text(room.title,maxLines = 1,fontWeight = FontWeight.Bold) }
        IconButton(onClick = { searching = !searching; query = "" },modifier = Modifier.background(panel,CircleShape)) { Icon(if (searching) Icons.Default.Close else Icons.Default.Search,"Поиск") }
    }
    Box(Modifier.fillMaxWidth().weight(1f)) {
        Canvas(Modifier.matchParentSize()) {
            repeat(140) { i -> drawCircle(Color.White.copy(alpha = 0.4f),(i%4+1)*0.6f,androidx.compose.ui.geometry.Offset(size.width*((i*331)%997)/997f,size.height*((i*i*31)%991)/991f)) }
        }
        LazyColumn(Modifier.fillMaxSize(),reverseLayout = true,verticalArrangement = Arrangement.spacedBy(6.dp)) {
            items(rows.asReversed().filter { it.text.contains(query,true) },key = { it.id }) { row ->
                val own = row.sender == client.self
                Row(Modifier.fillMaxWidth(),horizontalArrangement = if (own) Arrangement.End else Arrangement.Start) {
                    Column(Modifier.widthIn(max = 300.dp).background(if (own) Color(0xff484ac2) else panel,bubble).padding(12.dp)) {
                        if (!own) client.names[row.sender]?.let { Text(it,color = Color(0xffb0afff),fontSize = 13.sp) }
                        Text(row.text)
                        Text(clock.format(Date(row.time)),fontSize = 11.sp,color = Color.LightGray)
                    }
                }
            }
            if (client.fetching[room.id] == true) item { CircularProgressIndicator() }
            else if (client.exhausted[room.id] != true) item { TextButton(onClick = { client.load(room.id,true) }) { Text("Загрузить ещё") } }
        }
        if (greet && draft.isEmpty() && rows.isEmpty() && client.exhausted[room.id] == true)
            TextButton(onClick = { draft = "👋" },modifier = Modifier.align(Alignment.Center)) { Text("👋",fontSize = 65.sp) }
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        TextField(draft,{ draft = it },Modifier.weight(1f),enabled = !sending,shape = bubble,placeholder = { Text("Сообщение") },maxLines = 5)
        IconButton(enabled = !sending && draft.isNotBlank(),onClick = { if (protect && rows.isEmpty()) confirm = true else send() }) { Icon(Icons.Default.Send,"Отправить в MAX") }
    }
}
