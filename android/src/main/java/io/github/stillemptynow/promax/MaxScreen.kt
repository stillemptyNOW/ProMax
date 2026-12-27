package io.github.stillemptynow.promax

import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.input.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.collect
import java.text.DateFormat
import java.util.Date

@OptIn(ExperimentalFoundationApi::class)
@Composable internal fun ColumnScope.MaxScreen(client:MaxClient,protect:Boolean,greet:Boolean,local:()->Unit) {
    var value by remember(client.stage) { mutableStateOf("") }

    val folders = client.folders
    var tab by remember(folders) { mutableStateOf<String?>(null) }
    var archive by remember(folders) { mutableStateOf(false) }
    var lookup by remember(client.self) { mutableStateOf("") }
    var lookupContact by remember(client.self) { mutableStateOf<ContactProfileRoute?>(null) }
    var menu by remember { mutableStateOf(false) }
    var forget by remember { mutableStateOf(false) }
    var removal by remember { mutableStateOf<AccountSessions.Choice?>(null) }
    val alertOwner = client.self
    val requestAlerts = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { if (client.self == alertOwner && alertOwner > 0) client.changeAlerts(it) }
    if (client.issue != null || client.incoming) {
        fun dismiss() { if (client.issue != null) client.issue = null else client.incoming = false }
        AlertDialog(onDismissRequest = { dismiss() },title = { Text("ProMax") },
            text = { Text(client.issue ?: "Входящий звонок. Для ответа откройте приложение MAX.") },
            confirmButton = { TextButton(onClick = { dismiss() }) { Text("Закрыть") } })
    }
    if (forget) AlertDialog(onDismissRequest = { forget = false; removal = null },title = { Text("Удалить локальную сессию?") },
        text = { Text((removal?.owner?.let { "MAX · ID $it. " } ?: "") + "Для отзыва доступа завершите сеанс в разделе устройств MAX.") },
        confirmButton = { TextButton(onClick = { forget = false; client.clear(removal); removal = null; lookup = ""; value = "" }) { Text("Удалить") } },
        dismissButton = { TextButton(onClick = { forget = false; removal = null }) { Text("Отмена") } })
    lookupContact?.let { route ->
        ContactProfileDialog(client,route,client.names[route.peer],{ if (lookupContact == route) lookupContact = null },{ chat ->
            if (lookupContact == route && client.profileChat(route) == chat) {
                lookupContact = null; client.openRoom = chat
            }
        })
    }
    val room = client.openRoom?.let { client.rooms[it] }
    if (room != null && client.stage == Stage.READY) {
        key(client.self,room.id,client.chatRoute) {
            val host = receiptActivity(androidx.compose.ui.platform.LocalContext.current)
            val route = client.chatRoute
            var change by remember { mutableStateOf(false) }
            DisposableEffect(route,host) {
                onDispose { if (route != null) host?.unlockGate?.close(route) }
            }
            if (!client.liveAccounts || (host?.privacyActive == true && !change && client.mayEnter(room.id))) {
                Conversation(client,room,protect,greet,changeLock={ change = true }) { client.openRoom = null }
            } else {
                BackHandler { client.openRoom = null }
                val purpose = when {
                    !change -> ChatLockPolicy.Purpose.UNLOCK
                    client.locked(room.id) -> ChatLockPolicy.Purpose.DISABLE
                    else -> ChatLockPolicy.Purpose.ENABLE
                }
                if (host != null && route != null && host.privacyActive && client.lockedChats != null)
                    ChatAccessPanel(client,host,route,purpose)
                else Text("Доступ к чату закрыт")
                TextButton(onClick={ client.openRoom = null }) { Text("К списку чатов") }
            }
        }
        return
    }
    if (client.stage == Stage.READY) {
        ChatListHeader(syncEnabled=!client.busy,onSync={ client.authenticate("") }) {
            ChatListChromeButton("Меню",Icons.Default.MoreVert) { menu=true }
            DropdownMenu(expanded = menu,onDismissRequest = { menu = false }) {
                if (client.liveAccounts) DropdownMenuItem(text = { Text("Сменить или добавить аккаунт") },
                    enabled = !client.busy, onClick = { menu = false; client.chooseAccount() })
                if (folders != null) DropdownMenuItem(text = { Text("Папки и архив") }, onClick = {
                    menu = false
                    client.issue = "Удерживайте чат для выбора нескольких. Архив хранится только на этом устройстве. Папки MAX доступны для просмотра. Изменение отключено до проверки прав и подтверждения сервера."
                })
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
            Image(painterResource(R.drawable.fox),"ProMax",Modifier.size(80.dp))
            Text("ProMax",fontSize=28.sp,fontWeight=FontWeight.SemiBold)
            if (client.busy) {
                CircularProgressIndicator()
                Text(if (client.stage==Stage.SYNC) "Загрузка чатов…" else "Подключение…")
            } else if (client.registryUnavailable) {
                Text("Не удалось открыть хранилище аккаунтов")
                Button(onClick={client.chooseAccount()}) { Text("Повторить") }
            } else if (client.removalPending) {
                Text("Удаление сессии не завершено")
                Button(onClick={client.clear()}) { Text("Повторить удаление") }
            } else if (client.stage==Stage.OFFLINE) {
                if (client.offlineAvailable) {
                    var requested by remember { mutableStateOf(false) }
                    var copy by remember { mutableStateOf<CachedHistorySnapshot?>(null) }
                    if (!requested) TextButton(onClick={ requested=true }) {
                        Text("Мои недавние сообщения из открытого чата")
                    } else {
                        LaunchedEffect(Unit) { copy = client.readOffline() }
                        Text("Только свои подтверждённые сообщения до обрыва связи. Обновления недоступны.")
                        copy?.rooms?.singleOrNull()?.messages?.forEach { line ->
                            Text(line.text,Modifier.fillMaxWidth())
                        }
                        TextButton(onClick={ client.discardOffline() }) { Text("Очистить офлайн-копию") }
                    }
                }
                Text("Нет подключения",style=MaterialTheme.typography.titleLarge,fontWeight=FontWeight.SemiBold)
                Text("Проверьте интернет и повторите подключение к MAX.",style=MaterialTheme.typography.bodyMedium,color=MaterialTheme.colorScheme.onSurfaceVariant)
                Button(onClick={client.authenticate("")},modifier=Modifier.fillMaxWidth()) { Text("Повторить подключение") }
                if (client.liveAccounts && client.self > 0) TextButton(onClick={client.chooseAccount()}) { Text("Сменить или добавить аккаунт") }
                TextButton(onClick={forget=true}) { Text("Удалить сессию") }
            } else {
                val phone = client.stage==Stage.PHONE
                val pass = client.stage==Stage.PASSWORD
                Text(if (phone) "Вход в MAX" else if (pass) "Пароль второго фактора" else "Код подтверждения",fontSize = 22.sp,fontWeight = FontWeight.Bold)
                if (phone && client.choices.isNotEmpty()) {
                    client.choices.forEach { choice ->
                        Button(onClick={ value = ""; client.authenticate("", choice) }, modifier=Modifier.fillMaxWidth()) {
                            Text(choice.owner?.let { "Войти в MAX · ID $it" } ?: "Продолжить прежнюю сессию")
                        }
                        TextButton(onClick={ removal = choice; forget = true }) {
                            Text(choice.owner?.let { "Удалить сессию ID $it" } ?: "Удалить прежнюю сессию")
                        }
                    }
                    if (client.choices.any { it.owner == null }) return@Column
                    Text("Добавить другой аккаунт")
                }
                OutlinedTextField(value,{ value = it },Modifier.fillMaxWidth(),singleLine = true,
                    shape = RoundedCornerShape(14.dp),placeholder = { Text(if (phone) "+7 000 000-00-00" else if (pass) "Пароль" else "Код") },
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
                    Modifier.fillMaxWidth().background(Color(0xff352a20),RoundedCornerShape(12.dp)).padding(16.dp),color = Color(0xffffd39b))
                if (warning) AlertDialog(onDismissRequest = { warning = false },title = { Text("Запросить код?") },
                    text = { Text("Без 2FA другие сеансы MAX могут завершиться.") },
                    confirmButton = { TextButton(onClick = { warning = false; client.authenticate(value); value = "" }) { Text("Запросить код") } },
                    dismissButton = { TextButton(onClick = { warning = false }) { Text("Отмена") } })
                Button(enabled = if (phone) value.count { it in '0'..'9' } in 7..15 else value.isNotBlank(),onClick = { if (phone) warning = true else { client.authenticate(value); value = "" } }, modifier = Modifier.fillMaxWidth()) { Text(if (phone) "Получить код" else "Продолжить") }
                if (!phone) TextButton(onClick = { client.chooseAccount() }) { Text("Начать заново") }
                Text("Экспериментальный клиент. Данные входа отправляются напрямую в MAX. Сессия зашифрована на этом устройстве.",color = Color.LightGray,fontSize = 13.sp)
            }
        }
    } else {
        val state = key(folders) { folders?.state?.collectAsState()?.value ?:
            if (client.liveAccounts) FolderState() else FolderState(archived=emptySet()) }
        Column(Modifier.widthIn(max=720.dp).fillMaxWidth().align(Alignment.CenterHorizontally)
            .weight(1f),verticalArrangement=Arrangement.spacedBy(7.dp)) {
            val id = ContactMetadata.parseID(lookup)
            if (state.archived!=null) {
                ProMaxCompactSearch(lookup,{lookup = it},"Поиск по чатам или ID",Modifier.fillMaxWidth())
                if (id != null) TextButton(enabled=client.captureProfile(id)!=null,onClick = { lookupContact = client.captureProfile(id) }) { Text("Найти пользователя MAX по ID $id") }
            }
            val archived = state.archived.orEmpty()
            val tabs = remember(client.rooms, state.list, state.archived) {
                state.visibleTabs(client.rooms.values)
            }
            val active = tabs.firstOrNull { it.id == tab }
            LaunchedEffect(active, tab) { if (active == null) tab = null }
            var selected by remember(folders, active, archive, lookup) { mutableStateOf(emptySet<Long>()) }
            val choose: (String?) -> Unit = { tab = it; archive = false; lookup = "" }
            BackHandler(enabled = selected.isNotEmpty() || archive) {
                if (selected.isNotEmpty()) selected = emptySet() else choose(null)
            }
            if (folders != null) ChatFolderBar(state, tabs, active?.id, archive, selected, choose,
                retry = { client.retryFolders(folders) },
                cancel = { selected = emptySet() }, move = { add ->
                    client.changeArchive(folders, selected, add)
                    selected = emptySet()
                })
            val rooms = remember(client.rooms, active, archive, state.archived, lookup, client.lockedChats) {
                val safe = if (client.liveAccounts) privateListRows(client.rooms.values,client.lockedChats,lookup.isNotBlank())
                           else client.rooms.values
                state.visibleRooms(safe, active, archive, lookup, id)
            }
            val showArchive = folders != null && state.archived != null && !archive && active == null && lookup.isBlank()
            val roomDesign = client.designPreview?.takeIf { it.scene == OfflineDesignScene.ROOMS }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                if (state.archived==null) {
                    if (state.archiveError) ProMaxState("Архив недоступен","Повторите чтение локального архива, чтобы восстановить список чатов.",
                        Modifier.align(Alignment.Center))
                    else CircularProgressIndicator(Modifier.align(Alignment.Center))
                } else if (rooms.isEmpty() && roomDesign == null && !showArchive) {
                    val searching = lookup.isNotBlank()
                    ProMaxState(
                        if (client.busy) "Обновляем чаты" else if (searching) "Чаты не найдены" else if (archive) "Архив пуст" else "Нет чатов",
                        if (client.busy) "Получаем список из MAX" else if (searching) "Попробуйте другое имя или ID." else if (archive) "Удерживайте чат в списке и выберите «В архив»." else "В этом разделе пока нет чатов.",
                        Modifier.align(Alignment.Center),loading=client.busy
                    )
                } else LazyColumn(Modifier.fillMaxSize(), state = key(active?.id, archive, folders) { rememberLazyListState() }) {
                    if (showArchive) item(key = "local-archive") {
                        DeviceListDestination("Архив чатов","На этом устройстве",R.drawable.list_archive,
                            selected.isEmpty(),{ archive=true })
                    }
                    if (state.archived!=null && !archive && active==null && lookup.isBlank() && selected.isEmpty()) {
                        item(key="device-notes") {
                            DeviceListDestination("Локальные заметки","Только на устройстве",R.drawable.list_notes,true,local)
                        }
                    }
                    if (roomDesign != null) item(key = "demo-archive") { roomDesign.Content() }
                    items(rooms,key = { it.id }) { row ->
                        val checked = row.id in selected
                        val toggle: () -> Unit = { selected = if (checked) selected - row.id else selected + row.id }
                        val action = if (folders == null || state.archived == null || state.saving || row.id == 0L) {
                            Modifier.clickable { if (selected.isEmpty()) client.openRoom = row.id }
                        } else Modifier.combinedClickable(onLongClickLabel = "Выбрать чат", onLongClick = toggle,
                            onClick = { if (selected.isEmpty()) client.openRoom = row.id else toggle() })
                        Row(Modifier.fillMaxWidth().heightIn(min=61.dp).then(action).padding(vertical=6.dp),
                            verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(12.dp)) {
                            if (selected.isNotEmpty()) Checkbox(checked, onCheckedChange = null)
                            ListMonogram(row.title,44.dp)
                            Column(Modifier.weight(1f),verticalArrangement=Arrangement.spacedBy(4.dp)) {
                                Row(verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                                    Text(row.title,Modifier.weight(1f),fontSize=16.sp,fontWeight=FontWeight.SemiBold,maxLines=1,overflow=TextOverflow.Ellipsis)
                                    val time = remember(row.time) { proMaxRoomTime(row.time) }
                                    time?.let { Text(it,fontSize=11.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1) }
                                }
                                if (!archive && row.id in archived) Text("В архиве на устройстве",
                                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                val type = when (row.folderType) { "GROUP", "CHAT" -> "Группа"; "CHANNEL" -> "Канал"; else -> null }
                                val preview = if (client.locked(row.id)) "Чат закрыт" else listOfNotNull(type,row.preview.takeIf { it.isNotBlank() }).joinToString(" · ")
                                if (preview.isNotBlank()) Text(preview,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1,fontSize=14.sp,overflow=TextOverflow.Ellipsis)
                            }
                        }
                        ProMaxDivider(Modifier.padding(start=56.dp))
                    }
                }
            }
        }

    }
}

private fun receiptActivity(start: android.content.Context): MainActivity? {
    var context = start
    while (context is android.content.ContextWrapper) {
        if (context is MainActivity) return context
        val base = context.baseContext
        if (context === base) return null
        context = base
    }
    return context as? MainActivity
}

@Composable private fun ColumnScope.Conversation(client:MaxClient,room:Room,protect:Boolean,greet:Boolean,changeLock:()->Unit,exit:()->Unit) {
    val scope = rememberCoroutineScope()
    var draft by remember(room.id) { mutableStateOf("") }
    val draftKey = "draft." + client.self + "." + room.id
    var restored by remember(draftKey) { mutableStateOf(false) }
    var formatted by remember { mutableStateOf(false) }
    var quiet by remember { mutableStateOf(false) }
    var options by remember { mutableStateOf(false) }
    var fire by remember { mutableStateOf<Long?>(null) }
    var queue by remember(room.id,client.self) { mutableStateOf<List<Line>?>(null) }
    var queueScope by remember(room.id,client.self) { mutableStateOf<ReceiptScope?>(null) }
    val context = androidx.compose.ui.platform.LocalContext.current
    val owner = client.self
    val recording = remember(room.id,owner) { AndroidComposerRecordingModel(context) }
    val requestMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { recording.permissionResult(it) }
    val appearance = LocalProMaxAppearance.current
    val oled = appearance == NativeAppearance.oled
    val composerSurface = if (oled) Color(0xff262629) else MaterialTheme.colorScheme.surface
    val composerEdge = if (oled) Color(0xff45454a) else MaterialTheme.colorScheme.outline
    var emojiMenu by remember { mutableStateOf(false) }
    ComposerRecordingLifecycle(recording)
    LaunchedEffect(client.stage,client.incoming,draft) {
        if (client.stage != Stage.READY || client.incoming || draft.isNotBlank()) recording.cancel()
    }
    LaunchedEffect(draftKey) {
        try { draft = client.localText(draftKey) ?: ""; restored = true }
        catch (e:kotlinx.coroutines.CancellationException) { throw e }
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
        val expected=client.currentSendScope(room.id) ?: return
        scope.launch {
            try {
                val loaded=client.delayed(expected)
                if (client.currentSendScope(room.id)==expected) {
                    queueScope=expected; queue=loaded
                }
            }
            catch (e:kotlinx.coroutines.CancellationException) { throw e }
            catch (_:Exception) { if (client.currentSendScope(room.id)==expected) client.issue = "Не удалось загрузить отложенные." }
        }
    }
    val currentQueue=queue?.takeIf { queueScope!=null && client.currentSendScope(room.id)==queueScope }
        ?.let { client.visibleMessages(room.id,it) }
    LaunchedEffect(queueScope,currentQueue) {
        if (queue!=currentQueue) queue=currentQueue
        if (queue==null) queueScope=null
    }
    currentQueue?.let { items ->
        AlertDialog(onDismissRequest={queue=null;queueScope=null},title={Text("Отложенные сообщения")},text={
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (items.isEmpty()) Text("Нет отложенных сообщений")
                items.forEach {
                    Text(DateFormat.getDateTimeInstance().format(Date(it.fire.takeIf { time -> time>0 } ?: it.time)),color=Color.LightGray)
                    Text(it.text,Modifier.padding(bottom=12.dp))
                }
            }
        },confirmButton={TextButton(onClick={queue=null;queueScope=null}) { Text("Закрыть") }})
    }
    var reply by remember(room.id) { mutableStateOf<Line?>(null) }
    var results by remember(room.id,owner) { mutableStateOf<List<Line>?>(null) }
    var resultsScope by remember(room.id,owner) { mutableStateOf<ReceiptScope?>(null) }
    var running by remember { mutableStateOf(false) }
    var query by remember(room.id) { mutableStateOf("") }
    var searching by remember { mutableStateOf(false) }
    var showProfile by remember(room.id, client.self) { mutableStateOf<ContactProfileRoute?>(null) }
    var sending by remember { mutableStateOf(false) }
    val sendScope = client.currentSendScope(room.id)
    var confirmation by remember(sendScope) { mutableStateOf<AndroidTextSubmission?>(null) }
    val confirm = confirmation != null
    val sendWarning = sendScope?.let { client.unconfirmedSend(it) }
    var releaseWarning by remember(sendScope) { mutableStateOf<AndroidSendGate.Warning?>(null) }
    val selectionScope = client.currentDeleteScope(room.id)
    var selectedDeletes by remember(owner,room.id,selectionScope) { mutableStateOf<Set<String>>(emptySet()) }
    var deleteConfirmation by remember(owner,room.id,selectionScope) { mutableStateOf<DeleteConfirmation?>(null) }
    var deleteForEveryone by remember(selectionScope) { mutableStateOf(false) }
    var deleting by remember(selectionScope) { mutableStateOf(false) }
    val selectionMode = selectedDeletes.isNotEmpty() || deleting
    val rows = client.history[room.id].orEmpty()
    fun selectDelete(row: Line) {
        if (!deleting && row.id in selectedDeletes) selectedDeletes = selectedDeletes - row.id
        else if (!deleting && !searching && !sending && client.canDeleteOwn(room.id,row)) {
            if (selectedDeletes.size < MAX_DELETE_BATCH) {
                recording.cancel()
                selectedDeletes = selectedDeletes + row.id
            } else client.issue = "Можно выбрать не более $MAX_DELETE_BATCH сообщений за раз."
        }
    }
    fun deleteConfirmed(confirmation: DeleteConfirmation) {
        if (deleting || confirmation.scope != selectionScope || client.currentDeleteScope(room.id) != confirmation.scope) {
            deleteConfirmation = null
            return
        }
        val everyone = deleteForEveryone
        deleteConfirmation = null
        deleting = true
        scope.launch {
            try {
                val result = client.deleteOwn(confirmation,everyone)
                if (client.currentDeleteScope(room.id) == confirmation.scope) {
                    if (result == null) client.issue = "Выбранные записи больше не подтверждены или недоступны для удаления."
                    else {
                        selectedDeletes = selectedDeletes - result.confirmed.map { it.toString() }.toSet()
                        if (result.remaining.isNotEmpty()) client.issue =
                            "MAX подтвердил удаление ${result.confirmed.size} из ${result.requested.size}. Остальные не подтверждены. Проверьте историю; их повторное удаление здесь отключено."
                    }
                }
            } finally { deleting = false }
        }
    }
    val replyVisible = reply?.let { client.canReply(room.id,it) } ?: true
    val currentSearchResults = results?.takeIf { resultsScope!=null && resultsScope==client.currentSendScope(room.id) }
        ?.let { client.visibleMessages(room.id,it) }
    LaunchedEffect(rows,replyVisible,currentSearchResults) {
        val existing = rows.map { it.id }.toSet()
        selectedDeletes = selectedDeletes.intersect(existing)
        if (!replyVisible) {
            reply?.takeUnless { it.unavailableReply }?.let { reply = AndroidSendWire.unavailableReply(it) }
            // Never silently turn a reviewed reply into ordinary text send.
            confirmation = null
        }
        if (results != currentSearchResults) results = currentSearchResults
        if (results==null) resultsScope=null
    }
    val listState = rememberLazyListState()
    // Actual messages under the compact floating header are never eligible
    // for a read receipt until their unoccluded viewport portion qualifies.
    val headerHeight = 52.dp
    val density = LocalDensity.current
    val glassHeader = oled && Build.VERSION.SDK_INT>=31 && !searching && !selectionMode &&
        density.fontScale<=1.2f
    val headerPx = if (glassHeader) with(density) { headerHeight.roundToPx() } else 0
    val receiptOcclusion = rememberUpdatedState(headerPx)
    val receiptHost = remember(context) { receiptActivity(context) }
    val receiptRows = rememberUpdatedState(remember(rows) { rows.associateBy { it.id } })
    val receiptViewAllowed = LocalWindowInfo.current.isWindowFocused && !client.antiRead &&
        client.stage == Stage.READY && !client.incoming && client.issue == null &&
        !searching && query.isBlank() && results == null && !running && !sending && !confirm && releaseWarning == null &&
        showProfile == null && queue == null && !options && !emojiMenu && !recording.busy &&
        !selectionMode && deleteConfirmation == null
    val currentReceiptViewAllowed = rememberUpdatedState(receiptViewAllowed)
    fun visibleReceiptRows(): List<Line> {
        val layout = listState.layoutInfo
        return layout.visibleItemsInfo.mapNotNull { item ->
            if (!readReceiptVisibleBelowHeader(item.offset,item.size,layout.viewportStartOffset,
                    layout.viewportEndOffset,receiptOcclusion.value,layout.reverseLayout))
                null
            else (item.key as? String)?.let { receiptRows.value[it] }
        }
    }
    LaunchedEffect(room.id,owner,receiptViewAllowed) {
        if (!receiptViewAllowed) return@LaunchedEffect
        snapshotFlow {
            visibleReceiptRows().mapNotNull { row ->
                client.incomingTarget(room.id, row)
            }.maxWithOrNull(compareBy<ScopedIncomingTarget>({ it.target.mark },{ it.target.messageId }))
        }.collect { target ->
            if (target != null) client.markVisible(target) {
                currentReceiptViewAllowed.value &&
                    receiptHost?.canSendVisibleReadReceipt() == true &&
                    visibleReceiptRows().any { client.incomingTarget(room.id,it)==target }
            }
        }
    }
    val bubble = RoundedCornerShape(14.dp)

    val clock = remember { java.text.SimpleDateFormat("HH:mm",java.util.Locale.getDefault()) }
    LaunchedEffect(room.id) { client.load(room.id) }
    LaunchedEffect(query) { results = null; resultsScope = null }
    fun backFromConversation() {
        if (deleting) return
        if (selectedDeletes.isNotEmpty()) selectedDeletes = emptySet()
        else if (searching) { searching = false; query = "" }
        else if (!sending) exit()
    }
    BackHandler { backFromConversation() }
    fun captureSubmission(): AndroidTextSubmission? {
        val expected = sendScope ?: return null
        if (sending || sendWarning != null || !replyVisible || !restored || draft.isBlank() ||
            client.currentSendScope(room.id)!=expected) return null
        return AndroidTextSubmission(expected,draft,reply,formatted,fire,quiet)
    }
    fun send(submission: AndroidTextSubmission) {
        if (sending || client.currentSendScope(room.id)!=submission.scope) return
        // The confirmation may outlive a deletion/format or text change.
        // Never send a different draft from the one the user reviewed.
        if (draft!=submission.text || reply!=submission.reply || formatted!=submission.formatted ||
            fire!=submission.fire || quiet!=submission.quiet) {
            confirmation=null
            client.issue="Черновик изменился. Проверьте отправку повторно."
            return
        }
        confirmation=null
        sending=true
        scope.launch {
            try {
                if (client.send(submission) && client.currentSendScope(room.id)==submission.scope) {
                    if (submission.fire != null && client.issue == null) showQueue()
                    // A late ACK cannot erase a newly edited draft/reply.
                    if (draft==submission.text && reply==submission.reply && formatted==submission.formatted &&
                        fire==submission.fire && quiet==submission.quiet) {
                        draft=""; reply=null; query=""; searching=false; fire=null; quiet=false; formatted=false
                    }
                }
            } finally { sending=false }
        }
    }
    deleteConfirmation?.let { confirmation ->
        AlertDialog(onDismissRequest={ deleteConfirmation=null },title={Text("Удалить сообщений: ${confirmation.requested.size}?")},
            text={
                Column(verticalArrangement=Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment=Alignment.CenterVertically) {
                        RadioButton(selected=!deleteForEveryone,onClick={deleteForEveryone=false})
                        Text("Только у меня в MAX",Modifier.clickable { deleteForEveryone=false })
                    }
                    Row(verticalAlignment=Alignment.CenterVertically) {
                        RadioButton(selected=deleteForEveryone,onClick={deleteForEveryone=true})
                        Text("У всех участников",Modifier.clickable { deleteForEveryone=true })
                    }
                    Text("Действие нельзя отменить. Исчезнут только записи, удаление которых подтвердит MAX.")
                }
            },confirmButton={TextButton(onClick={deleteConfirmed(confirmation)}) { Text("Удалить",color=MaterialTheme.colorScheme.error) }},
            dismissButton={TextButton(onClick={deleteConfirmation=null}) { Text("Отмена") }})
    }
    confirmation?.let { reviewed ->
        AlertDialog(onDismissRequest={confirmation=null},title={Text("Отправить в «${room.title}»?")},
            text={Text((reviewed.fire?.let { DateFormat.getDateTimeInstance().format(Date(it)) + " · " } ?: "") + reviewed.text.take(160))},
            confirmButton={TextButton(enabled=replyVisible && sendWarning==null,onClick={send(reviewed)}){Text("Отправить")}},
            dismissButton={TextButton(onClick={confirmation=null}){Text("Отмена")}})
    }
    releaseWarning?.let { warning ->
        AlertDialog(onDismissRequest={releaseWarning=null},title={Text("Разрешить повторную отправку?")},
            text={Text("MAX не подтвердил прошлую отправку. Проверьте историю и отложенные: повтор может создать дубликат. Ничего не отправится автоматически.")},
            confirmButton={TextButton(onClick={
                releaseWarning=null
                sendScope?.let { client.releaseUnconfirmedSend(it,warning) }
            }){Text("Разрешить повтор")}},dismissButton={TextButton(onClick={releaseWarning=null}){Text("Отмена")}})
    }
    showProfile?.let { route ->
        val known = client.names[route.peer] ?: room.title.takeIf { client.profileChat(route) == room.id }
        ContactProfileDialog(client,route,known,{ if (showProfile == route) showProfile = null },
            onSearchChat={
                if (showProfile==route && client.profileRouteValid(route) && client.profileChat(route)==room.id) {
                    showProfile=null; searching=true; query=""
                }
            })
    }
    val headerProfile = room.peer?.let { client.captureProfile(it,room.id) }
    fun openProfile() {
        showProfile = headerProfile?.takeIf { client.profileRouteValid(it) }
    }
    val headerSurface = if (oled) Color(0xff262629) else MaterialTheme.colorScheme.surfaceContainerHigh
    val headerEdge = if (oled) Color(0xff414146) else MaterialTheme.colorScheme.outlineVariant
    val header: @Composable (Boolean) -> Unit = { glass ->
        val capsule = if (glass) headerSurface.copy(alpha=0.76f) else headerSurface
        Row(Modifier.fillMaxWidth().heightIn(min=52.dp),horizontalArrangement=Arrangement.spacedBy(8.dp),verticalAlignment=Alignment.CenterVertically) {
            IconButton(onClick={ backFromConversation() },
                enabled=!sending && !deleting,modifier=Modifier.size(48.dp).clip(CircleShape).background(capsule).border(1.dp,headerEdge,CircleShape)) {
                if (selectionMode || !oled) Icon(if (selectionMode) Icons.Default.Close else Icons.Default.ArrowBack,
                    if (selectionMode) "Отменить выбор" else "Назад",modifier=Modifier.size(22.dp))
                else {
                    val tint=MaterialTheme.colorScheme.onSurface
                    Canvas(Modifier.size(20.dp).semantics { contentDescription="Назад" }) {
                        val w=size.width
                        val h=size.height
                        val chevron=androidx.compose.ui.graphics.Path().apply {
                            moveTo(w*.62f,h*.17f)
                            lineTo(w*.28f,h*.5f)
                            lineTo(w*.62f,h*.83f)
                        }
                        drawPath(chevron,tint,style=androidx.compose.ui.graphics.drawscope.Stroke(
                            width=2.2.dp.toPx(),cap=StrokeCap.Round,join=androidx.compose.ui.graphics.StrokeJoin.Round))
                    }
                }
            }
            if (selectionMode) Text("Выбрано: ${selectedDeletes.size}",Modifier.weight(1f),fontSize=18.sp,fontWeight=FontWeight.SemiBold)
            else if (searching) ProMaxCompactSearch(query,{query=it},"Поиск по чату",Modifier.weight(1f))
            else {
                val chatType = when (room.folderType) { "DIALOG" -> "Личный чат"; "GROUP", "CHAT" -> "Группа"; "CHANNEL" -> "Канал"; else -> null }
                val capsuleShape=RoundedCornerShape(24.dp)
                Box(Modifier.weight(1f),contentAlignment=Alignment.Center) {
                Column((if (oled) Modifier.widthIn(max=206.dp) else Modifier).fillMaxWidth()
                    .heightIn(min=48.dp).clip(capsuleShape)
                    .background(capsule).border(1.dp,headerEdge,capsuleShape)
                    .then(if (headerProfile != null) Modifier.clickable { openProfile() } else Modifier)
                    .padding(horizontal=12.dp,vertical=3.dp),
                    horizontalAlignment=Alignment.CenterHorizontally,verticalArrangement=Arrangement.Center) {
                    Text(room.title,fontSize=16.sp,lineHeight=19.sp,fontWeight=FontWeight.SemiBold,maxLines=1,overflow=TextOverflow.Ellipsis)
                    chatType?.let { Text(it,fontSize=11.sp,lineHeight=14.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1) }
                }
                }
            }
            // In a verified dialog search is in the profile (like iOS); keep
            // the direct control for groups, unknown profiles, and active search.
            if (!selectionMode && (!oled || searching || headerProfile==null)) IconButton(onClick={ searching = !searching; query = "" },
                modifier=Modifier.size(48.dp).clip(CircleShape).background(capsule).border(1.dp,headerEdge,CircleShape)) {
                Icon(if (searching) Icons.Default.Close else Icons.Default.Search,if (searching) "Закрыть поиск" else "Поиск",modifier=Modifier.size(21.dp))
            }
            if (!selectionMode && !searching && room.peer != null) IconButton(onClick={openProfile()},enabled=headerProfile!=null,
                modifier=Modifier.size(48.dp).semantics { contentDescription="Открыть пользователя" }) {
                if (oled) ListMonogram(client.names[room.peer] ?: room.title,44.dp)
                else ProMaxAvatar(room.peer,client.names[room.peer] ?: room.title,44.dp)
            }
        }
    }

    if (!glassHeader) {
        header(false)
        Spacer(Modifier.height(2.dp))
    }
    if (searching && query.isNotBlank()) TextButton(enabled = !running,onClick = {
        val term = query
        val expected=client.currentSendScope(room.id)
        if (expected!=null) {
            running = true
            scope.launch {
                try {
                    val hits = client.search(expected,term)
                    if (term==query && client.currentSendScope(room.id)==expected) {
                        resultsScope=expected; results=hits
                    }
                } catch (e:kotlinx.coroutines.CancellationException) { throw e }
                catch (_:Exception) { if (client.currentSendScope(room.id)==expected) client.issue = "Не удалось выполнить поиск в MAX." }
                finally { running = false }
            }
        }
    }) { Text(currentSearchResults?.let { "Результаты MAX · " + it.size + " (до 50)" } ?: "Искать на сервере MAX") }
    BoxWithConstraints(Modifier.fillMaxWidth().weight(1f)) {
        val design = client.designPreview?.takeIf { it.scene == OfflineDesignScene.MEDIA || it.scene == OfflineDesignScene.SECURITY }
        val visibleRows = currentSearchResults ?: client.visibleMessages(room.id,rows.filter { it.text.contains(query,true) })
        val maxBubbleWidth = if (oled) minOf((maxWidth-26.dp).coerceAtLeast(1.dp),
            if (maxWidth>=576.dp) 390.dp else 288.dp) else minOf(maxWidth*.84f,320.dp)
        val group = oled && query.isEmpty() && results == null && !searching
        val zone = java.time.ZoneId.systemDefault()
        val selectionBubbleWidth = minOf(maxBubbleWidth,(maxWidth-48.dp).coerceAtLeast(0.dp))
        if (visibleRows.isEmpty() && design == null) {
            Box(Modifier.fillMaxSize().padding(top=if (glassHeader) headerHeight else 0.dp)) {
            when {
                client.fetching[room.id] == true || running -> ProMaxState(
                    if (running) "Поиск сообщений" else "Загружаем сообщения", "Получаем данные из MAX",
                    Modifier.align(Alignment.Center),loading=true)
                query.isNotBlank() -> ProMaxState("Сообщения не найдены","Измените запрос или выполните поиск в MAX.",
                    Modifier.align(Alignment.Center))
                client.exhausted[room.id] == true -> ProMaxState("Пока нет сообщений","Начните разговор, когда будете готовы.",
                    Modifier.align(Alignment.Center),action=if (greet && draft.isEmpty()) "Добавить приветствие" else null,
                    onAction={ draft = "👋" })
                else -> ProMaxState("История пока недоступна","Попробуйте повторить загрузку.",
                    Modifier.align(Alignment.Center),action="Повторить загрузку",onAction={ client.load(room.id) })
            }
            }
        } else LazyColumn(Modifier.fillMaxSize().then(if (glassHeader) Modifier.frostedChatTop(headerHeight) else Modifier),
            state=listState,reverseLayout=true,
            verticalArrangement=Arrangement.spacedBy(if (oled) 3.dp else 4.dp,Alignment.Bottom),
            contentPadding=PaddingValues(top=if (glassHeader) headerHeight+5.dp else 5.dp,bottom=5.dp)) {
            if (design != null) item(key="demo-visual-${design.scene}") { design.Content() }
            itemsIndexed(visibleRows.asReversed(),key={_,row -> row.id}) { reverseIndex,row ->
                val i = visibleRows.lastIndex-reverseIndex
                val joinsPrevious = group && i>0 && visibleRows[i-1].let {
                    ConversationOutline.canJoin(it.sender,it.time,row.sender,row.time,zone)
                }
                val joinsNext = group && i<visibleRows.lastIndex && visibleRows[i+1].let {
                    ConversationOutline.canJoin(row.sender,row.time,it.sender,it.time,zone)
                }
                val own = row.sender == client.self
                val selectable = !searching && results == null && !deleting && !sending && !recording.busy &&
                    client.canDeleteOwn(room.id,row)
                Row(Modifier.fillMaxWidth().padding(top=if (oled && !joinsPrevious) 2.dp else 0.dp),
                    horizontalArrangement=if (own) Arrangement.End else Arrangement.Start,
                    verticalAlignment=Alignment.CenterVertically) {
                    if (selectionMode) {
                        if (selectable || row.id in selectedDeletes) {
                            val checked = row.id in selectedDeletes
                            Box(Modifier.size(44.dp).clickable(enabled=!deleting) { selectDelete(row) }.semantics {
                                contentDescription=if (checked) "Выбрано" else "Выбрать сообщение"
                            },contentAlignment=Alignment.Center) {
                                Box(Modifier.size(24.dp).clip(CircleShape)
                                    .background(if (checked) ProMaxPalette.accent else Color.Transparent)
                                    .border(1.dp,if (checked) ProMaxPalette.accent else composerEdge,CircleShape),
                                    contentAlignment=Alignment.Center) {
                                    if (checked) Icon(Icons.Default.Check,null,Modifier.size(15.dp),tint=Color.Black)
                                }
                            }
                        } else Spacer(Modifier.width(44.dp))
                        if (own) Spacer(Modifier.weight(1f))
                    }
                    val width = if (selectionMode) selectionBubbleWidth else maxBubbleWidth
                    LineBubble(client,room.id,row,own,room.peer == null && !joinsPrevious,clock,width,!joinsNext,
                        selectionMode,selectable,{selectDelete(row)}) { reply = client.reviewReply(room.id,row) }
                    if (selectionMode && !own) Spacer(Modifier.weight(1f))
                }
            }
            if (client.fetching[room.id] == true) item {
                Box(Modifier.fillMaxWidth().padding(4.dp),contentAlignment=Alignment.Center) { CircularProgressIndicator(Modifier.size(20.dp),strokeWidth=2.dp) }
            } else if (results == null && client.exhausted[room.id] != true) item {
                Box(Modifier.fillMaxWidth(),contentAlignment=Alignment.Center) { TextButton(onClick={client.load(room.id,true)}) { Text("Загрузить ещё") } }
            }
        }
        if (glassHeader) Box(Modifier.fillMaxWidth().height(headerHeight).align(Alignment.TopCenter)
            // Hit-test this overlay, not blurred message controls in the gap.
            // Observe the Final pass only; ordinary child buttons retain their input.
            .pointerInput(Unit) {
                awaitPointerEventScope { while (true) awaitPointerEvent(PointerEventPass.Final) }
            }
            .background(Color.Black.copy(alpha=0.48f)),contentAlignment=Alignment.Center) { header(true) }
    }

    if (selectionMode) {
        val enabled = selectionScope != null && !deleting && selectedDeletes.isNotEmpty() && selectedDeletes.all { key ->
            rows.any { it.id == key && client.canDeleteOwn(room.id,it) }
        }
        Row(Modifier.fillMaxWidth().padding(4.dp),verticalAlignment=Alignment.CenterVertically,
            horizontalArrangement=Arrangement.spacedBy(8.dp)) {
            if (deleting) CircularProgressIndicator(Modifier.size(22.dp))
            Text(if (deleting) "Ждём подтверждение MAX" else "Выбрано: ${selectedDeletes.size}",Modifier.weight(1f))
            TextButton(enabled=enabled,onClick={
                deleteForEveryone=false
                deleteConfirmation=selectionScope?.let { client.prepareOwnDeletion(it,selectedDeletes) }
                if (deleteConfirmation == null) client.issue = "Выбранные записи больше не подтверждены."
            }) {
                Icon(Icons.Default.Delete,null,tint=MaterialTheme.colorScheme.error)
                Text("Удалить",color=MaterialTheme.colorScheme.error)
            }
        }
    } else {
    reply?.let {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("↩ " + if (replyVisible) it.text else "Сообщение недоступно",
                Modifier.weight(1f),maxLines=1,fontSize=13.sp,overflow=TextOverflow.Ellipsis)
            IconButton(onClick={reply=null;confirmation=null}) { Icon(Icons.Default.Close,"Отмена ответа") }
        }
    }
    sendWarning?.let { warning ->
        Row(verticalAlignment=Alignment.CenterVertically) {
            Text("Отправка не подтверждена MAX",Modifier.weight(1f),style=MaterialTheme.typography.bodySmall)
            TextButton(onClick={releaseWarning=warning}) { Text("Проверил историю") }
        }
    }
    AddressCard(draft)
    if (formatted) Text(MessageFormat.parse(draft,true).render(),maxLines=3)
    if (quiet) Text("Без звука",fontSize=13.sp)
    fire?.let { TextButton(onClick={fire=null}) { Text(DateFormat.getDateTimeInstance().format(Date(it)) + "  ×") } }
    ComposerRecordingPanel(recording)
    Row(verticalAlignment = Alignment.Bottom,horizontalArrangement=Arrangement.spacedBy(8.dp)) {
        Box {
            IconButton(onClick={options=true},enabled=!sending && !recording.busy,
                modifier=Modifier.size(48.dp).clip(CircleShape).background(composerSurface).border(1.dp,composerEdge,CircleShape)) {
                NativeComposerGlyph(ComposerGlyph.PAPERCLIP,"Вложения и параметры сообщения")
            }
            DropdownMenu(expanded=options,onDismissRequest={options=false}) {
                if (client.liveAccounts) DropdownMenuItem(
                    text={ Text(if (client.locked(room.id)) "Снять защиту чата" else "Защитить чат биометрией") },
                    enabled=!client.privacySaving && !sending && draft.isBlank(),
                    onClick={ options=false; changeLock() })
                DropdownMenuItem(text={Text("Вложения пока недоступны")},onClick={},enabled=false)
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
        Row(Modifier.weight(1f).heightIn(min=48.dp).clip(RoundedCornerShape(23.dp))
            .background(composerSurface).border(.8.dp,composerEdge,RoundedCornerShape(23.dp)),
            verticalAlignment=Alignment.CenterVertically) {
            BasicTextField(draft,{draft=it},Modifier.weight(1f).padding(start=14.dp,top=10.dp,bottom=10.dp),
                enabled=!sending && restored && !recording.busy,maxLines=6,
                textStyle=MaterialTheme.typography.bodyLarge.copy(color=MaterialTheme.colorScheme.onSurface),
                cursorBrush=SolidColor(MaterialTheme.colorScheme.primary),decorationBox={ field ->
                    Box { if (draft.isEmpty()) Text("Сообщение",color=if (oled) Color(0xffa3a3a5) else MaterialTheme.colorScheme.onSurfaceVariant,
                        style=MaterialTheme.typography.bodyLarge); field() }
                })
            Box {
                IconButton(onClick={emojiMenu=true},enabled=!sending && restored && !recording.busy,
                    modifier=Modifier.size(48.dp)) {
                    NativeComposerGlyph(ComposerGlyph.EMOJI,"Добавить эмодзи")
                }
                DropdownMenu(expanded=emojiMenu,onDismissRequest={emojiMenu=false}) {
                    listOf("😀","😂","❤️","👍","🔥","😢","🎉","👋").chunked(4).forEach { emojis ->
                        Row(Modifier.padding(horizontal=4.dp)) {
                            emojis.forEach { emoji ->
                                TextButton(onClick={draft+=emoji;emojiMenu=false},contentPadding=PaddingValues(0.dp),
                                    modifier=Modifier.size(48.dp)) { Text(emoji,fontSize=22.sp) }
                            }
                        }
                    }
                }
            }
        }
        if (draft.isNotBlank()) {
            IconButton(enabled=!sending && restored && !recording.busy && sendScope!=null &&
                replyVisible && sendWarning==null,onClick={
                val submission=captureSubmission()
                if (submission!=null) {
                    if (submission.fire!=null || (protect && rows.isEmpty())) confirmation=submission
                    else send(submission)
                }
            },
                modifier=Modifier.size(48.dp).clip(CircleShape).background(ProMaxPalette.accent)) {
                NativeComposerGlyph(ComposerGlyph.SEND,"Отправить в MAX")
            }
        } else {
            NativeComposerRecordButton(recording,enabled=!sending && restored,
                background=composerSurface,outline=composerEdge,begin={ locked ->
                    recording.begin(locked=locked,permissionRequest={ requestMic.launch(android.Manifest.permission.RECORD_AUDIO) }) {
                        owner > 0 && client.self==owner && client.openRoom==room.id &&
                            client.stage==Stage.READY && !client.incoming &&
                            context.applicationContext !is OfflineUiSnapshotSource
                    }
                })
        }
    }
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
@Composable private fun LineBubble(client:MaxClient,chat:Long,item:Line,own:Boolean,showSender:Boolean,clock:DateFormat,maxBubbleWidth:Dp,terminal:Boolean,
    selectingDelete:Boolean,selectableDelete:Boolean,onSelect:()->Unit,reply:()->Unit) {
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
    LaunchedEffect(key,item.displayScope) {
        local=if (client.canInteractMessage(chat,item)) runCatching { client.localText(key) }.getOrNull()
            .takeIf { client.canInteractMessage(chat,item) } else null
    }
    fun perform(block:suspend ()->Unit) {
        if (busy || selectingDelete || !client.canInteractMessage(chat,item)) return
        menu = false
        busy = true
        scope.launch {
            try { if (client.canInteractMessage(chat,item)) block() }
            catch (e:kotlinx.coroutines.CancellationException) { throw e }
            catch (_:Exception) { if (client.canInteractMessage(chat,item)) client.issue = "Не удалось применить действие." }
            finally { busy = false }
        }
    }
    Box {
        val appearance = LocalProMaxAppearance.current
        val outlined = appearance == NativeAppearance.oled
        val outline = remember(own,terminal) { ConversationBubbleShape(own,terminal) }
        val corners = if (outlined) outline else RoundedCornerShape(topStart=16.dp,topEnd=16.dp,
            bottomStart=if (own) 16.dp else 6.dp,bottomEnd=if (own) 6.dp else 16.dp)
        val ink = if (outlined) Modifier.oledBubbleInk(outline) else Modifier.background(
            if (own) ProMaxPalette.outgoing else ProMaxPalette.incoming(appearance),corners)
        val displayed = local ?: item.text
        val rendered = MessageFormat(displayed,if (local == null) item.spans else org.json.JSONArray()).render()
        val timestamp = item.time.takeIf { it in 1L..253_402_300_799_999L }?.let { clock.format(Date(it)) }
        val delivery = if (own && local == null) client.delivery(chat, item) else null
        val stamp = listOfNotNull("Локально".takeIf { local != null },timestamp).joinToString(" · ")
        val hasAddress = remember(displayed) { android.util.Patterns.WEB_URL.matcher(displayed).find() }
        val inline = outlined && local == null && !hasAddress && reaction.isBlank()
        Column(Modifier.widthIn(max=maxBubbleWidth).then(ink).clip(corners)
            .combinedClickable(enabled=!busy && (!selectingDelete || selectableDelete),
                onLongClick={ if (selectingDelete) onSelect() else if (client.canInteractMessage(chat,item)) menu=true },
                onClick={ if (selectingDelete) onSelect() })
            .padding(start=if (!outlined) 12.dp else if (own) 9.dp else 15.dp,
                end=if (!outlined) 12.dp else if (own) 15.dp else 9.dp,
                top=if (outlined) 5.dp else 8.dp,bottom=if (outlined) 5.dp else 8.dp),
            verticalArrangement=Arrangement.spacedBy(3.dp)) {
            if (!own && showSender) client.names[item.sender]?.let {
                Text(it,color=ProMaxPalette.accent,fontSize=12.sp,fontWeight=FontWeight.Medium,maxLines=1,overflow=TextOverflow.Ellipsis)
            }
            item.quote?.let { quote ->
                val author=item.quoteSender?.let { sender ->
                    if (sender==client.self) "Вы" else client.names[sender]?.takeIf { it.isNotBlank() }
                }
                if (outlined) {
                    val accent=if (item.quoteSender==client.self) Color.White.copy(alpha=.88f)
                        else if (author!=null) Color(0xff96b8eb) else Color(0xffd1d1d1)
                    Row(Modifier.height(IntrinsicSize.Min).background(accent.copy(alpha=.11f),RoundedCornerShape(7.dp))
                        .padding(start=2.dp,end=7.dp,top=4.dp,bottom=4.dp),horizontalArrangement=Arrangement.spacedBy(7.dp)) {
                        Box(Modifier.width(2.5.dp).fillMaxHeight().background(accent,RoundedCornerShape(2.dp)))
                        Column(Modifier.weight(1f,fill=false),verticalArrangement=Arrangement.spacedBy(2.dp)) {
                            author?.let {
                                Text(it,Modifier.semantics { contentDescription="Автор цитаты: $it" },
                                    color=accent,fontWeight=FontWeight.SemiBold,fontSize=12.sp,maxLines=1,overflow=TextOverflow.Ellipsis)
                            }
                            Text(quote,Modifier.semantics { contentDescription="Цитата: $quote" },
                                maxLines=2,color=Color.White.copy(alpha=.88f),fontSize=12.sp,overflow=TextOverflow.Ellipsis)
                        }
                    }
                } else Column {
                    author?.let { Text(it,fontSize=12.sp,fontWeight=FontWeight.SemiBold,maxLines=1,overflow=TextOverflow.Ellipsis) }
                    Text("↩ " + quote,maxLines=2,color=if (own) Color(0xffe5e5e5) else Color.LightGray,
                        fontSize=12.sp,overflow=TextOverflow.Ellipsis)
                }
            }
            if (inline) {
                OledTextAndTime(rendered,stamp,delivery,(maxBubbleWidth-24.dp).coerceAtLeast(0.dp))
            } else {
                Text(rendered,color=Color(0xfff3f3f7),fontSize=16.sp,lineHeight=21.sp)
                AddressCard(displayed)
                if (outlined) {
                    if (reaction.isNotBlank() || stamp.isNotBlank()) {
                        Row(Modifier.align(Alignment.End),verticalAlignment=Alignment.CenterVertically,
                            horizontalArrangement=Arrangement.spacedBy(6.dp)) {
                            if (reaction.isNotBlank()) Text(reaction,Modifier.background(ProMaxPalette.oledQuote,RoundedCornerShape(10.dp))
                                .border(1.dp,ProMaxPalette.oledMessageOutline,RoundedCornerShape(10.dp))
                                .padding(horizontal=6.dp,vertical=2.dp),fontSize=12.sp)
                            if (stamp.isNotBlank()) MessageStamp(stamp, delivery, ProMaxPalette.oledMetadata)
                        }
                    }
                } else {
                    val metadata = listOfNotNull(reaction.takeIf { it.isNotBlank() },stamp.takeIf { it.isNotBlank() }).joinToString(" · ")
                    if (metadata.isNotBlank()) MessageStamp(metadata, delivery,
                        if (own) Color(0xffe5e5e5) else MaterialTheme.colorScheme.onSurfaceVariant, Modifier.align(Alignment.End))
                }
            }
        }

        DropdownMenu(expanded=menu && !selectingDelete && client.canInteractMessage(chat,item),onDismissRequest={menu=false}) {
            if (own && client.liveAccounts) DropdownMenuItem(
                text={Text(if (selectableDelete) "Выбрать для удаления" else "Удаление недоступно для этой записи")},
                enabled=selectableDelete,onClick={menu=false;onSelect()})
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
                if (client.canInteractMessage(chat,item)) context.getSystemService(android.content.ClipboardManager::class.java)
                    .setPrimaryClip(android.content.ClipData.newPlainText("ProMax",local ?: item.text))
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

private val stampStyle = TextStyle(fontSize=11.sp,lineHeight=14.sp,letterSpacing=0.sp)
private val oledBodyStyle = TextStyle(fontSize=17.sp,lineHeight=21.sp,color=Color.White,letterSpacing=0.sp)

private fun deliveryLabel(delivery:Delivery?) = when (delivery) {
    Delivery.READ -> "Прочитано собеседником"
    Delivery.SENT -> "Отправлено, подтверждено MAX"
    null -> ""
}

@Composable
private fun MessageStamp(text:String,delivery:Delivery?,color:Color,modifier:Modifier=Modifier) {
    val density = LocalDensity.current
    Row(modifier,verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(3.dp)) {
        Text(text,style=stampStyle,color=color,maxLines=1,softWrap=false)
        if (delivery!=null) {
            val read = delivery == Delivery.READ
            val units = if (read) 15 else 10
            Canvas(Modifier.size(with(density){units.sp.toDp()},with(density){10.sp.toDp()}).semantics {
                contentDescription=deliveryLabel(delivery)
            }) {
                val x=size.width/units
                val y=size.height/10f
                val path=androidx.compose.ui.graphics.Path().apply {
                    moveTo(x,5.7f*y);lineTo(3.7f*x,8.3f*y);lineTo(9.1f*x,1.9f*y)
                    if (read) { moveTo(5.9f*x,6.7f*y);lineTo(7.6f*x,8.3f*y);lineTo(13.9f*x,1.9f*y) }
                }
                drawPath(path,Color.White,style=androidx.compose.ui.graphics.drawscope.Stroke(
                    width=1.35f*x,cap=StrokeCap.Round,join=androidx.compose.ui.graphics.StrokeJoin.Round))
            }
        }
    }
}

// One measured, indivisible timestamp/check run follows the actual formatted text.
// When a last line is full the footer wraps as a unit; previous lines retain their spans.
@Composable
private fun OledTextAndTime(text:AnnotatedString,stamp:String,delivery:Delivery?,available:Dp) {
    if (stamp.isBlank()) { Text(text,style=oledBodyStyle);return }
    val density=LocalDensity.current
    val measurer=rememberTextMeasurer()
    val stampSize=measurer.measure(stamp,style=stampStyle,softWrap=false).size
    val widthPx=with(density) { stampSize.width + when (delivery) {
        null -> 0
        Delivery.SENT -> 3.dp.roundToPx()+10.sp.roundToPx()
        Delivery.READ -> 3.dp.roundToPx()+15.sp.roundToPx()
    } }
    val width=with(density){widthPx.toFloat().toSp()}
    val height=with(density){stampSize.height.toFloat().toSp()}
    val footerColor=Color(0xff969696)
    if (with(density){available.roundToPx()} < widthPx) {
        Column(horizontalAlignment=Alignment.End) {
            Text(text,Modifier.align(Alignment.Start),style=oledBodyStyle)
            // Very large accessibility type in a narrow pane: no clipped inline placeholder.
            Text(stamp,style=stampStyle,color=footerColor)
            if (delivery!=null) MessageStamp("",delivery,footerColor)
        }
        return
    }
    val annotation=remember(text,stamp,delivery) { buildAnnotatedString {
        append(text); append(OLED_STAMP_JOINER)
        appendInlineContent("stamp",listOf(stamp,deliveryLabel(delivery)).filter { it.isNotBlank() }.joinToString(", "))
    } }
    Text(annotation,style=oledBodyStyle,inlineContent=mapOf("stamp" to InlineTextContent(
        Placeholder(width,height,PlaceholderVerticalAlign.TextBottom)
    ) { MessageStamp(stamp,delivery,footerColor) }))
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

@Composable private fun ChatAccessPanel(client:MaxClient,host:MainActivity,route:ChatRoute,purpose:ChatLockPolicy.Purpose) {
    val gate = host.unlockGate
    var pending by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    Text(when(purpose) {
        ChatLockPolicy.Purpose.UNLOCK -> "Чат закрыт"
        ChatLockPolicy.Purpose.ENABLE -> "Защитить чат на этом устройстве?"
        ChatLockPolicy.Purpose.DISABLE -> "Снять защиту на этом устройстве?"
    }, style=MaterialTheme.typography.titleLarge)
    Text("Подойдёт любая сильная биометрия, зарегистрированная на устройстве. Название чата останется в списке.")
    message?.let { Text(it) }
    Button(enabled=!pending,onClick={
        val ids = client.lockedChats
        val ticket = gate.select(route)
        if (ticket != null && gate.loaded(route,ticket,ids)) {
            message = null
            gate.startPrompt(route,purpose)
            pending = true
        } else message = "Вновь откройте чат и повторите проверку."
    }) { Text(if (pending) "Проверка…" else "Подтвердить биометрией") }
    LaunchedEffect(pending) {
        if (!pending) return@LaunchedEffect
        repeat(300) {
            val failure = gate.failure
            if (failure != null) {
                message = when(failure) {
                    PromptResult.NOT_ENROLLED -> "Добавьте биометрию в настройках устройства."
                    PromptResult.CANCELLED -> "Проверка отменена."
                    PromptResult.LOCKOUT -> "Система временно заблокировала проверку."
                    else -> "Сильная биометрия недоступна. Требуется Android 11 или новее."
                }
                pending = false
                return@LaunchedEffect
            }
            if (purpose == ChatLockPolicy.Purpose.UNLOCK) {
                client.admit(route,gate)
                if (client.mayEnter(route.scope.chat)) return@LaunchedEffect
            } else {
                client.commitProtection(route,gate)
                if (client.chatRoute !== route) return@LaunchedEffect
            }
            kotlinx.coroutines.delay(150)
        }
        gate.close(route)
        pending = false
        message = "Повторите проверку."
    }
}
