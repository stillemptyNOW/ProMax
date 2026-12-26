package io.github.stillemptynow.promax

import org.json.JSONObject
import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import java.text.DateFormat
import java.util.Date
import java.util.Locale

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
    onOpenChat: ((Long) -> Unit)? = null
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
            Column(Modifier.fillMaxSize().padding(horizontal=16.dp,vertical=8.dp),verticalArrangement=Arrangement.spacedBy(12.dp)) {
                Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically) {
                    IconButton(onClick=onDismiss,modifier=Modifier.size(48.dp).clip(CircleShape)
                        .background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
                        Icon(Icons.Default.ArrowBack,"Назад")
                    }
                    Text("Профиль",Modifier.weight(1f),fontSize=17.sp,fontWeight=FontWeight.SemiBold,textAlign=TextAlign.Center)
                    Spacer(Modifier.width(48.dp))
                }
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()),
                    horizontalAlignment=Alignment.CenterHorizontally,verticalArrangement=Arrangement.spacedBy(14.dp)) {
                    if (!client.liveAccounts)
                        Text("Офлайн-пример",fontSize=10.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
                    if (hasProfile) {
                        Spacer(Modifier.height(12.dp))
                        ProMaxAvatar(id,title,108.dp)
                        Text(title,fontSize=26.sp,fontWeight=FontWeight.SemiBold,textAlign=TextAlign.Center)
                        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
                            .background(MaterialTheme.colorScheme.surfaceContainerHigh).padding(14.dp),
                            verticalArrangement=Arrangement.spacedBy(8.dp)) {
                            Text("Информация",fontSize=13.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
                            Row(Modifier.fillMaxWidth().heightIn(min=48.dp).clip(RoundedCornerShape(10.dp))
                                .clickable(role=Role.Button) {
                                    if (client.profileRouteValid(route))
                                        context.getSystemService(ClipboardManager::class.java)
                                            ?.setPrimaryClip(ClipData.newPlainText("MAX ID",id.toString()))
                                    else onDismiss()
                                }.padding(horizontal=8.dp,vertical=8.dp),
                                verticalAlignment=Alignment.CenterVertically,
                                horizontalArrangement=Arrangement.spacedBy(10.dp)) {
                                Column(Modifier.weight(1f),verticalArrangement=Arrangement.spacedBy(3.dp)) {
                                    Text("ID MAX: $id",fontSize=17.sp,color=MaterialTheme.colorScheme.onSurface)
                                    Text("Нажмите, чтобы скопировать",fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                Text("Копировать",fontSize=12.sp,color=MaterialTheme.colorScheme.primary)
                            }
                            found?.registrationTime?.let { time ->
                                ProMaxDivider()
                                Text("Дата регистрации:",fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
                                Text(DateFormat.getDateInstance(DateFormat.MEDIUM,Locale("ru","RU")).format(Date(time)),fontSize=17.sp)
                            }
                        }
                    }
                    // A previously captured exact dialog is usable independently
                    // of whether contact metadata is available.
                    if (existingChat != null && onOpenChat != null) {
                        Button(onClick={
                            client.profileChat(route)?.let(onOpenChat) ?: onDismiss()
                        },modifier=Modifier.widthIn(min=160.dp)) { Text("Открыть чат") }
                    }
                    if (loading) CircularProgressIndicator(Modifier.size(26.dp))
                    else if (failed) Text("Не удалось получить данные MAX.",color=MaterialTheme.colorScheme.onSurfaceVariant)
                    else if (!hasProfile) ProMaxState("Пользователь не найден","MAX не вернул данные для этого ID.")
                    design?.Content()
                }
            }
        }
    }
}
