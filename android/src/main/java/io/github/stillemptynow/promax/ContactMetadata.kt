package io.github.stillemptynow.promax

import org.json.JSONObject
import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.Search
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException

internal data class ContactMetadata(val id: Long, val name: String?, val registrationTime: Long?) {
    companion object {
        fun parseID(query: String): Long? {
            val term = query.trim()
            return term.takeIf { it.isNotEmpty() && it.all { c -> c in '0'..'9' } }
                ?.toLongOrNull()?.takeIf { it > 0 }
        }

        private fun integer(value: Any?): Long? = when (value) {
            is Long -> value
            is Int -> value.toLong()
            is Short -> value.toLong()
            is Byte -> value.toLong()
            else -> null
        }

        fun registrationTime(value: Any?, now: Long = System.currentTimeMillis()): Long? =
            integer(value)?.takeIf { it in 1..now }

        fun exact(response: JSONObject, id: Long, now: Long = System.currentTimeMillis()): ContactMetadata? {
            if (id <= 0) return null
            val contacts = response.optJSONArray("contacts") ?: return null
            val person = (0 until contacts.length()).mapNotNull { contacts.optJSONObject(it) }
                .firstOrNull { integer(it.opt("id")) == id } ?: return null
            val names = person.optJSONArray("names")
            val labels = if (names == null) emptyList() else (0 until names.length()).mapNotNull { names.optJSONObject(it) }
            val label = labels.firstOrNull { it.optString("type") == "ONEME" } ?: labels.firstOrNull()
            val full = listOf(label?.opt("firstName") as? String, label?.opt("lastName") as? String)
                .filterNotNull().joinToString(" ")
            val name = ((label?.opt("name") as? String) ?: full).trim().takeIf { it.isNotEmpty() }
            return ContactMetadata(id, name, registrationTime(person.opt("registrationTime"), now))
        }

        fun accepts(account: Long, generation: Int, currentAccount: Long, currentGeneration: Int, ready: Boolean): Boolean =
            ready && account > 0 && account == currentAccount && generation == currentGeneration
    }
}

// Captured at the initiating tap, not derived from a changing Room.peer
// during recomposition. A same-account reconnect is a different scope.
internal data class ContactProfileRoute(
    val owner:Long,val generation:Int,val peer:Long,val chat:Long?,val isolated:Boolean,
    val fromConversation:Boolean=false
) {
    fun accepts(currentOwner:Long,currentGeneration:Int,ready:Boolean,currentIsolated:Boolean,
        room:Room?,currentOpenRoom:Long?):Boolean {
        if (!ready || owner <= 0L || peer <= 0L || owner != currentOwner ||
            generation != currentGeneration || isolated != currentIsolated) return false
        if (fromConversation && (chat == null || currentOpenRoom != chat)) return false
        if (chat == null) return room == null
        val existing = room ?: return false
        val receipt = existing.receipt ?: return false
        return chat != 0L && existing.id == chat && existing.peer == peer && existing.folderType == "DIALOG" &&
            receipt.peer == peer && receipt.scope == ReceiptScope(owner,generation,chat)
    }
}

@Composable internal fun ContactProfileDialog(
    client: MaxClient,
    route: ContactProfileRoute,
    knownName: String?,
    onDismiss: () -> Unit,
    onOpenChat: ((Long) -> Unit)? = null,
    onSearchChat: (() -> Unit)? = null
) {
    val id = route.peer
    val valid = client.profileRouteValid(route)
    var found by remember(route) { mutableStateOf<ContactMetadata?>(null) }
    var loading by remember(route) { mutableStateOf(true) }
    var failed by remember(route) { mutableStateOf(false) }
    val context = LocalContext.current
    LaunchedEffect(route,valid) {
        if (!valid) { onDismiss(); return@LaunchedEffect }
        try {
            val result = client.contactMetadata(route)
            if (client.profileRouteValid(route)) found = result
        }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { if (client.profileRouteValid(route)) failed = true }
        finally { loading = false }
    }
    if (!valid) return
    val hasProfile = found != null || knownName != null
    val existingChat = client.profileChat(route)
    val title = if (hasProfile) found?.name ?: knownName ?: "MAX $id" else "Профиль MAX"
    val design = client.designPreview?.takeIf { it.scene == OfflineDesignScene.PROFILE }
    Dialog(onDismissRequest=onDismiss,properties=DialogProperties(usePlatformDefaultWidth=false)) {
        Surface(Modifier.fillMaxSize(),color=MaterialTheme.colorScheme.background) {
            val colors = MaterialTheme.colorScheme
            val canIdentify = ListProfilePresentation.mayShowId(id,route.owner,found?.id,client.names.containsKey(id))
            fun copyID() {
                if (canIdentify && client.profileRouteValid(route)) {
                    context.getSystemService(ClipboardManager::class.java)
                        ?.setPrimaryClip(ClipData.newPlainText("MAX ID",id.toString()))
                } else onDismiss()
            }
            // Native dialog decor fits system windows; never paint a fake status bar.
            Box(Modifier.fillMaxSize(),contentAlignment=Alignment.TopCenter) {
                Column(Modifier.widthIn(max=640.dp).fillMaxWidth().padding(horizontal=14.dp)) {
                    Row(Modifier.fillMaxWidth().padding(top=4.dp),verticalAlignment=Alignment.CenterVertically) {
                        ChatListChromeButton("Назад",Icons.Default.ArrowBack,onClick=onDismiss)
                    }
                    Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState())
                        .padding(vertical=12.dp),horizontalAlignment=Alignment.CenterHorizontally) {
                        if (hasProfile) {
                            ListMonogram(title,86.dp)
                            Spacer(Modifier.height(8.dp))
                            Text(title,fontSize=23.sp,lineHeight=29.sp,fontWeight=FontWeight.SemiBold,
                                textAlign=TextAlign.Center)
                            Spacer(Modifier.height(16.dp))
                        }
                        val canOpen = existingChat != null && (onOpenChat != null || route.fromConversation)
                        if (canOpen) {
                            Row(horizontalArrangement=Arrangement.spacedBy(14.dp),
                                verticalAlignment=Alignment.CenterVertically) {
                                ProfileChatAction {
                                    val chat=client.profileChat(route)
                                    if (chat!=null && onOpenChat!=null) onOpenChat(chat) else onDismiss()
                                }
                                if (route.fromConversation && onSearchChat!=null) {
                                    Column(Modifier.widthIn(min=64.dp).padding(horizontal=8.dp),
                                        horizontalAlignment=Alignment.CenterHorizontally) {
                                        IconButton(onClick={
                                            if (client.profileRouteValid(route) && client.profileChat(route)==route.chat)
                                                onSearchChat()
                                        },modifier=Modifier.size(48.dp)) {
                                            Icon(Icons.Default.Search,"Поиск по чату",Modifier.size(22.dp))
                                        }
                                        Text("Поиск",fontSize=13.sp,lineHeight=17.sp)
                                    }
                                }
                            }
                            Spacer(Modifier.height(14.dp))
                        }
                        if (hasProfile && canIdentify) {
                            Text("Информация MAX",Modifier.fillMaxWidth().padding(horizontal=4.dp,vertical=5.dp),
                                fontSize=13.sp,color=colors.onSurfaceVariant)
                            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(colors.surfaceContainer)) {
                                ProfileValueRow("ID MAX",id.toString(),onClick=::copyID)
                                found?.registrationTime?.let { time ->
                                    ProMaxDivider(Modifier.padding(horizontal=12.dp))
                                    ProfileValueRow("Дата регистрации",
                                        ListProfilePresentation.registrationDate(time))
                                }
                            }
                        }
                        if (loading) CircularProgressIndicator(Modifier.padding(12.dp).size(26.dp))
                        else if (failed) Text("Не удалось получить данные MAX.",color=colors.onSurfaceVariant)
                        else if (!hasProfile) ProMaxState("Пользователь не найден","MAX не вернул данные для этого ID.")
                        design?.Content()
                    }
                }
            }
        }
    }
}
