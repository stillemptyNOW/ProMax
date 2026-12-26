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

    var lookup by remember { mutableStateOf("") }
    var lookupContact by remember(client.self) { mutableStateOf<Long?>(null) }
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
    lookupContact?.let { id ->
        ContactProfileDialog(client,id,client.names[id],{ lookupContact = null },{ chat ->
            lookupContact = null; client.openRoom = chat
        })
    }
    val room = client.openRoom?.let { client.rooms[it] }
    if (room != null && client.stage == Stage.READY) {
        Conversation(client,room,protect,greet) { client.openRoom = null }
        return
    }
    if (client.stage == Stage.READY) Row(verticalAlignment = Alignment.CenterVertically) {
        Text(if (client.stage==Stage.READY) "Чаты" else "ProMax",Modifier.weight(1f),fontSize = 32.sp,fontWeight = FontWeight.Bold)
        if (client.stage==Stage.READY) IconButton(enabled = !client.busy,onClick = { client.authenticate("") }) { Icon(Icons.Default.Refresh,"Синхронизация") }
        Box {
            IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert,"Меню") }
            DropdownMenu(expanded = menu,onDismissRequest = { menu = false }) {
                DropdownMenuItem(text = { Text("Локальные заметки") },onClick = { menu = false; local() })
                if (client.stage == Stage.READY || client.alerts) DropdownMenuItem(text = { Text(if (client.alerts) "Отключить оповещения" else "Фоновое соединение и оповещения") },onClick = {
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
            Text("ProMax",fontSize = 34.sp,fontWeight = FontWeight.Bold)
            if (client.busy) {
                CircularProgressIndicator()
                Text(if (client.stage==Stage.SYNC) "Загрузка чатов…" else "Подключение…")
            } else if (client.stage==Stage.OFFLINE) {
                TextButton(onClick = { forget = true }) { Text("Удалить сессию") }
                Button(onClick = { client.authenticate("") }) { Text("Повторить подключение") }
            } else {
                val phone = client.stage==Stage.PHONE
                val pass = client.stage==Stage.PASSWORD
                Text(if (phone) "Вход в MAX" else if (pass) "Пароль второго фактора" else "Код подтверждения",fontSize = 22.sp,fontWeight = FontWeight.Bold)
                OutlinedTextField(value,{ value = it },Modifier.fillMaxWidth(),singleLine = true,
                    shape = CircleShape,placeholder = { Text(if (phone) "+7 000 000-00-00" else if (pass) "Пароль" else "Код") },
                    keyboardOptions = KeyboardOptions(keyboardType = if (phone) KeyboardType.Phone else if (pass) KeyboardType.Password else KeyboardType.NumberPassword),
                    visualTransformation = if (phone) VisualTransformation.None else PasswordVisualTransformation())
                var warning by remember { mutableStateOf(false) }
                if (phone) {
                    var expanded by remember { mutableStateOf(false) }
                    Box {
                        OutlinedButton(onClick = { expanded = true },modifier = Modifier.fillMaxWidth()) { Text("Device Spoof  ·  " + client.model) }
                        DropdownMenu(expanded = expanded,onDismissRequest = { expanded = false }) {
                            listOf("Без подмены","iPhone Duo","iPhone 15 Pro").forEach { model ->
                                DropdownMenuItem(text = { Text(model) },onClick = { client.chooseModel(model); expanded = false })
                            }
                        }
                    }
                    if (client.model != "Без подмены") Text("Меняются данные профиля сессии. IP остаётся видимым. Возможна дополнительная проверка.",fontSize = 13.sp)
                }
                Text(if (phone) "Без двухэтапной проверки вход может завершить другие сеансы MAX." else if (pass) "Никому не сообщайте пароль MAX." else "Проверьте сообщения MAX. Код может прийти туда вместо SMS. Никому его не сообщайте.",
                    Modifier.fillMaxWidth().background(Color(0xff352a20),RoundedCornerShape(20.dp)).padding(16.dp),color = Color(0xffffd39b))
                if (warning) AlertDialog(onDismissRequest = { warning = false },title = { Text("Запросить код?") },
                    text = { Text("Без 2FA другие сеансы MAX могут завершиться.") },
                    confirmButton = { TextButton(onClick = { warning = false; client.authenticate(value); value = "" }) { Text("Запросить код") } },
                    dismissButton = { TextButton(onClick = { warning = false }) { Text("Отмена") } })
                Button(enabled = if (phone) value.count { it in '0'..'9' } in 7..15 else value.isNotBlank(),onClick = { if (phone) warning = true else { client.authenticate(value); value = "" } }, modifier = Modifier.fillMaxWidth()) { Text(if (phone) "Получить код" else "Продолжить") }
                if (!phone) TextButton(onClick = { client.clear() }) { Text("Начать заново") }
                Text("Экспериментальный клиент. Данные входа отправляются напрямую в MAX. Сессия зашифрована на этом устройстве.",color = Color.LightGray,fontSize = 13.sp)
            }
        }
    } else {
        OutlinedTextField(lookup,{lookup = it},Modifier.fillMaxWidth(),shape = CircleShape,singleLine = true,placeholder = { Text("Чаты, сообщения или ID") })
        val id = ContactMetadata.parseID(lookup)
        if (id != null) TextButton(onClick = { lookupContact = id }) { Text("Найти пользователя MAX по ID $id") }
        val rooms = client.rooms.values.filter { it.title.contains(lookup,true) || it.preview.contains(lookup,true) || (id != null && it.peer == id) }.sortedByDescending { it.time }
        val roomDesign = client.designPreview?.takeIf { it.scene == OfflineDesignScene.ROOMS }
        LazyColumn(Modifier.weight(1f)) {
            if (roomDesign != null) item(key = "demo-archive") { roomDesign.Content() }
            if (rooms.isEmpty()) item { Text("Чаты не найдены",color = Color.LightGray) }
            items(rooms,key = { it.id }) { row ->
                Row(Modifier.fillMaxWidth().clickable { client.openRoom = row.id }.padding(vertical = 10.dp),verticalAlignment = Alignment.CenterVertically,horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.size(52.dp).background(Color(0xff5655d2),CircleShape),contentAlignment = Alignment.Center) { Text(row.title.take(1),fontWeight = FontWeight.Bold) }
                    Column(Modifier.weight(1f)) {
                        Text(row.title,fontWeight = FontWeight.Bold,maxLines = 1)
                        roomDesign?.RoomBadge(row.id)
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
    val draftKey = "draft." + client.self + "." + room.id
    var restored by remember(draftKey) { mutableStateOf(false) }
    var formatted by remember { mutableStateOf(false) }
    var quiet by remember { mutableStateOf(false) }
    var options by remember { mutableStateOf(false) }
    var fire by remember { mutableStateOf<Long?>(null) }
    var queue by remember { mutableStateOf<List<Line>?>(null) }
    val context = androidx.compose.ui.platform.LocalContext.current
    LaunchedEffect(draftKey) {
        try { draft = client.localText(draftKey) ?: ""; restored = true }
        catch (_:Exception) { client.issue = "Не удалось восстановить черновик." }
    }
    LaunchedEffect(draft,restored) {
        if (restored) {
            try { client.saveLocal(draftKey,draft.takeIf { it.isNotBlank() }) }
            catch (e:kotlinx.coroutines.CancellationException) { throw e }
            catch (_:Exception) { client.issue = "Не удалось сохранить черновик." }
        }
    }
    fun showQueue() {
        scope.launch {
            try { queue = client.delayed(room.id) }
            catch (e:kotlinx.coroutines.CancellationException) { throw e }
            catch (_:Exception) { client.issue = "Не удалось загрузить отложенные." }
        }
    }
    queue?.let { items ->
        AlertDialog(onDismissRequest={queue=null},title={Text("Отложенные сообщения")},text={
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (items.isEmpty()) Text("Нет отложенных сообщений")
                items.forEach {
                    Text(DateFormat.getDateTimeInstance().format(Date(it.fire.takeIf { time -> time>0 } ?: it.time)),color=Color.LightGray)
                    Text(it.text,Modifier.padding(bottom=12.dp))
                }
            }
        },confirmButton={TextButton(onClick={queue=null}) { Text("Закрыть") }})
    }
    var reply by remember(room.id) { mutableStateOf<Line?>(null) }
    var results by remember(room.id) { mutableStateOf<List<Line>?>(null) }
    var running by remember { mutableStateOf(false) }
    var query by remember(room.id) { mutableStateOf("") }
    var searching by remember { mutableStateOf(false) }
    var showProfile by remember(room.id, client.self) { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val rows = client.history[room.id].orEmpty()
    val bubble = RoundedCornerShape(21.dp)
    val panel = ProMaxPalette.toolbar(LocalProMaxAppearance.current)
    val clock = remember { DateFormat.getTimeInstance(DateFormat.SHORT) }
    LaunchedEffect(room.id) { client.load(room.id) }
    LaunchedEffect(query) { results = null }
    BackHandler { if (searching) { searching = false; query = "" } else if (!sending) exit() }
    fun send() {
        if (sending) return
        confirm = false; sending = true
        scope.launch {
            if (client.send(room.id,draft,reply,formatted,fire,quiet)) {
                if (fire != null && client.issue == null) showQueue()
                draft = ""; reply = null; query = ""; searching = false; fire = null; quiet = false; formatted = false
            }
            sending = false
        }
    }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false },title = { Text("Отправить в «${room.title}»?") },
        text = { Text((fire?.let { DateFormat.getDateTimeInstance().format(Date(it)) + " · " } ?: "") + draft.take(160)) },confirmButton = { TextButton(onClick = { send() }) { Text("Отправить") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Отмена") } })
    if (showProfile) room.peer?.let { peer ->
        ContactProfileDialog(client,peer,client.names[peer] ?: room.title,{ showProfile = false })
    }
    Row(Modifier.fillMaxWidth(),horizontalArrangement = Arrangement.spacedBy(10.dp),verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = exit,enabled = !sending,modifier = Modifier.background(panel,CircleShape)) { Icon(Icons.Default.ArrowBack,"Назад") }
        if (searching) OutlinedTextField(query,{query = it},Modifier.weight(1f),shape = CircleShape,singleLine = true,placeholder = { Text("Поиск по чату") })
        else {
            Box(Modifier.weight(1f).background(panel,CircleShape).padding(12.dp),contentAlignment = Alignment.Center) { Text(room.title,maxLines = 1,fontWeight = FontWeight.Bold) }
            if (room.peer != null) IconButton(onClick = { showProfile = true }) { Icon(Icons.Default.Person,"Профиль пользователя") }
        }
        IconButton(onClick = { searching = !searching; query = "" },modifier = Modifier.background(panel,CircleShape)) { Icon(if (searching) Icons.Default.Close else Icons.Default.Search,"Поиск") }
    }
    if (searching && query.isNotBlank()) TextButton(enabled = !running,onClick = {
        val term = query
        running = true
        scope.launch {
            try {
                val hits = client.search(room.id,term)
                if (term == query) results = hits
            } catch (e:kotlinx.coroutines.CancellationException) { throw e }
            catch (_:Exception) { client.issue = "Не удалось выполнить поиск в MAX." }
            finally { running = false }
        }
    }) { Text(results?.let { "Результаты MAX · " + it.size + " (до 50)" } ?: "Искать на сервере MAX") }
    Box(Modifier.fillMaxWidth().weight(1f)) {
        if (LocalProMaxAppearance.current != NativeAppearance.oled) Canvas(Modifier.matchParentSize()) {
            repeat(140) { i -> drawCircle(Color.White.copy(alpha = 0.4f),(i%4+1)*0.6f,androidx.compose.ui.geometry.Offset(size.width*((i*331)%997)/997f,size.height*((i*i*31)%991)/991f)) }
        }
        val design = client.designPreview?.takeIf { it.scene == OfflineDesignScene.MEDIA || it.scene == OfflineDesignScene.SECURITY }
        LazyColumn(Modifier.fillMaxSize(),reverseLayout = true,verticalArrangement = Arrangement.spacedBy(6.dp)) {
            if (design != null) item(key = "demo-visual-${design.scene}") { design.Content() }
            items((results ?: rows.filter { it.text.contains(query,true) }).asReversed(),key = { it.id }) { row ->
                val own = row.sender == client.self
                Row(Modifier.fillMaxWidth(),horizontalArrangement = if (own) Arrangement.End else Arrangement.Start) {
                    LineBubble(client,room.id,row,own,clock) { reply = row }
                }
            }
            if (client.fetching[room.id] == true) item { CircularProgressIndicator() }
            else if (results == null && client.exhausted[room.id] != true) item { TextButton(onClick = { client.load(room.id,true) }) { Text("Загрузить ещё") } }
        }
        if (greet && draft.isEmpty() && rows.isEmpty() && client.exhausted[room.id] == true)
            TextButton(onClick = { draft = "👋" },modifier = Modifier.align(Alignment.Center)) { Text("👋",fontSize = 65.sp) }
    }
    reply?.let {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("↩ " + it.text, Modifier.weight(1f),maxLines = 1)
            IconButton(onClick = { reply = null }) { Icon(Icons.Default.Close,"Отмена ответа") }
        }
    }
    AddressCard(draft)
    if (formatted) Text(MessageFormat.parse(draft,true).render(),maxLines=3)
    if (quiet) Text("Без звука",fontSize=13.sp)
    fire?.let { TextButton(onClick={fire=null}) { Text(DateFormat.getDateTimeInstance().format(Date(it)) + "  ×") } }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box {
            IconButton(onClick={options=true},enabled=!sending) { Icon(Icons.Default.Add,"Параметры сообщения") }
            DropdownMenu(expanded=options,onDismissRequest={options=false}) {
                DropdownMenuItem(text={Text(if (quiet) "Включить звук" else "Без звука")},onClick={options=false;quiet=!quiet})
                DropdownMenuItem(text={Text("Отправить позже")},onClick={
                    options=false
                    val c=java.util.Calendar.getInstance().apply { add(java.util.Calendar.HOUR_OF_DAY,1) }
                    android.app.DatePickerDialog(context,{ _,year,month,day ->
                        android.app.TimePickerDialog(context,{ _,hour,minute ->
                            c.set(year,month,day,hour,minute,0)
                            c.set(java.util.Calendar.MILLISECOND,0)
                            fire=c.timeInMillis
                        },c.get(java.util.Calendar.HOUR_OF_DAY),c.get(java.util.Calendar.MINUTE),true).show()
                    },c.get(java.util.Calendar.YEAR),c.get(java.util.Calendar.MONTH),c.get(java.util.Calendar.DAY_OF_MONTH)).show()
                })
                DropdownMenuItem(text={Text("Отложенные сообщения")},onClick={options=false;showQueue()})
                DropdownMenuItem(text={Text(if (formatted) "Отключить разметку" else "Включить разметку")},onClick={options=false;formatted=!formatted})
                Mark.entries.forEach { mark ->
                    DropdownMenuItem(text={Text(mark.title + "  " + mark.marker)},enabled=draft.isNotBlank(),onClick={
                        options=false; formatted=true; draft=mark.marker+draft+mark.marker
                    })
                }
            }
        }
        TextField(draft,{ draft = it },Modifier.weight(1f),enabled = !sending && restored,shape = bubble,placeholder = { Text("Сообщение") },maxLines = 5,colors=proMaxComposerColors())
        IconButton(enabled = !sending && draft.isNotBlank(),onClick = { if (fire != null || (protect && rows.isEmpty())) confirm = true else send() }) { Icon(Icons.Default.Send,"Отправить в MAX") }
    }
}

@Composable internal fun Conference(client: MaxClient, open:(String)->Unit) {
    var confirm by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    var link by remember(client.self) { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    val context = androidx.compose.ui.platform.LocalContext.current
    Button(onClick = { confirm = true },enabled = !busy) { Text("Создать ссылку на звонок") }
    if (failed) Text("Не удалось создать конференцию.")
    if (confirm) AlertDialog(onDismissRequest = { confirm = false },title = { Text("Создать конференцию MAX?") },
        text = { Text("Разговор откроется в MAX. Поделиться приглашением можно отдельно.") },
        confirmButton = { TextButton(onClick = {
            confirm = false
            busy = true
            scope.launch {
                try { failed = false; link = client.conference() }
                catch (cancel:kotlinx.coroutines.CancellationException) { throw cancel }
                catch (_:Exception) { link = ""; failed = true }
                finally { busy = false }
            }
        }) { Text("Создать") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Отмена") } })
    if (link.isNotEmpty()) {
        TextButton(onClick = { open(link) }) { Text("Открыть конференцию в MAX") }
        TextButton(onClick = {
            val share = android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain").putExtra(android.content.Intent.EXTRA_TEXT,link)
            context.startActivity(android.content.Intent.createChooser(share,"Приглашение"))
        }) { Text("Поделиться приглашением") }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable private fun LineBubble(client:MaxClient,chat:Long,item:Line,own:Boolean,clock:DateFormat,reply:()->Unit) {
    val key = "${client.self}:$chat:${item.id}"
    val scope = rememberCoroutineScope()
    val context = androidx.compose.ui.platform.LocalContext.current
    var local by remember(key) { mutableStateOf<String?>(null) }
    var menu by remember { mutableStateOf(false) }
    var draft by remember { mutableStateOf("") }
    var edit by remember { mutableStateOf(false) }
    var deviceOnly by remember { mutableStateOf(true) }
    var reaction by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(key) { local = runCatching { client.localText(key) }.getOrNull() }
    fun perform(block:suspend ()->Unit) {
        if (busy) return
        menu = false
        busy = true
        scope.launch {
            try { block() }
            catch (e:kotlinx.coroutines.CancellationException) { throw e }
            catch (_:Exception) { client.issue = "Не удалось применить действие." }
            finally { busy = false }
        }
    }
    Box {
        Column(Modifier.widthIn(max=300.dp).background(if (own) Color(0xff484ac2) else ProMaxPalette.incoming(LocalProMaxAppearance.current),RoundedCornerShape(21.dp))
            .combinedClickable(enabled = !busy,onLongClick = { menu = true },onClick = {}).padding(12.dp)) {
            if (!own) client.names[item.sender]?.let { Text(it,color = Color(0xffb0afff),fontSize = 13.sp) }
            item.quote?.let { Text("↩ " + it,maxLines=2,color=if (own) Color(0xffe5e5e5) else Color.LightGray,fontSize=13.sp) }
            Text(MessageFormat(local ?: item.text,if (local == null) item.spans else org.json.JSONArray()).render())
            AddressCard(local ?: item.text)
            Text(reaction + (if (local != null) " Локально · " else " ") + clock.format(Date(item.time)),fontSize=11.sp,color=if (own) Color(0xffe5e5e5) else Color.LightGray)
        }
        DropdownMenu(expanded=menu,onDismissRequest={menu=false}) {
            if (item.id.toLongOrNull() != null) {
                Row {
                    listOf("👍","❤️","😂","🔥","😢").forEach { emoji ->
                        Text(emoji,Modifier.clickable { perform { client.react(chat,item,emoji); reaction = emoji } }.padding(9.dp),fontSize=23.sp)
                    }
                }
                DropdownMenuItem(text={ Text("Убрать реакцию") },onClick={ perform { client.react(chat,item,null); reaction = "" } })
                DropdownMenuItem(text={ Text("Ответить") },onClick={ menu=false; reply() })
                if (own && item.editable && local == null) DropdownMenuItem(text={ Text("Изменить в MAX") },onClick={ menu=false; deviceOnly=false; draft=item.text; edit=true })
            }
            DropdownMenuItem(text={Text("Копировать")},onClick={
                context.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("ProMax",local ?: item.text))
                menu=false
            })
            DropdownMenuItem(text={Text("Изменить локально")},onClick={ menu=false; deviceOnly=true; draft=local ?: item.text; edit=true })
            if (local != null) DropdownMenuItem(text={Text("Вернуть оригинал")},onClick={ perform { client.saveLocal(key,null); local=null } })
        }
    }
    if (edit) AlertDialog(onDismissRequest={edit=false},title={Text(if (deviceOnly) "Только на устройстве" else "Изменить в MAX")},
        text={TextField(draft,{draft=it})}, confirmButton={ TextButton(enabled=draft.isNotBlank(),onClick={
            edit=false
            perform {
                if (deviceOnly) { client.saveLocal(key,draft); local=draft }
                else client.edit(chat,item,draft)
            }
        }) { Text("Сохранить") } },dismissButton={TextButton(onClick={edit=false}) {Text("Отмена")}})
}

@Composable private fun AddressCard(text:String) {
    val uri = remember(text) {
        val matcher = android.util.Patterns.WEB_URL.matcher(text)
        if (!matcher.find()) null else android.net.Uri.parse(matcher.group()).takeIf {
            it.scheme in listOf("https","http") && !it.host.isNullOrBlank() && it.userInfo == null
        }
    } ?: return
    var hidden by remember(uri) { mutableStateOf(false) }
    if (!hidden) Row(Modifier.fillMaxWidth().background(Color(0x33111111),RoundedCornerShape(14.dp)).padding(8.dp),verticalAlignment=Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(uri.host.orEmpty(),fontWeight=FontWeight.Bold,maxLines=1)
            Text(uri.toString(),maxLines=2,fontSize=12.sp)
        }
        IconButton(onClick={hidden=true}) { Icon(Icons.Default.Close,"Скрыть предпросмотр") }
    }
}
