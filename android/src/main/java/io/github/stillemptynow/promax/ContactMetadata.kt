package io.github.stillemptynow.promax

import org.json.JSONObject
import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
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

@Composable internal fun ContactProfileDialog(
    client: MaxClient,
    id: Long,
    knownName: String?,
    onDismiss: () -> Unit,
    onOpenChat: ((Long) -> Unit)? = null
) {
    val owner = client.self
    if (client.stage != Stage.READY || owner <= 0) return
    var found by remember(id, owner) { mutableStateOf<ContactMetadata?>(null) }
    var loading by remember(id, owner) { mutableStateOf(true) }
    var failed by remember(id, owner) { mutableStateOf(false) }
    val context = LocalContext.current
    LaunchedEffect(id, owner) {
        try { found = client.contactMetadata(id) }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { failed = true }
        finally { loading = false }
    }
    val hasProfile = found != null || knownName != null
    val existingChat = client.rooms.values.firstOrNull { it.peer == id }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (hasProfile) found?.name ?: knownName ?: "MAX $id" else "Профиль MAX") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                client.designPreview?.takeIf { it.scene == OfflineDesignScene.PROFILE }?.Content()
                if (hasProfile) {
                    TextButton(onClick = {
                        context.getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText("MAX ID", id.toString()))
                    }) { Text("ID MAX: $id · Копировать") }
                    found?.registrationTime?.let { time ->
                        Text("Дата регистрации: " + DateFormat.getDateInstance(DateFormat.MEDIUM, Locale("ru", "RU")).format(Date(time)))
                    }
                }
                if (loading) CircularProgressIndicator()
                else if (failed) Text("Не удалось получить данные MAX.")
                else if (!hasProfile) Text("Пользователь не найден.")
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Закрыть") } },
        dismissButton = {
            if (existingChat != null && onOpenChat != null) {
                TextButton(onClick = { onOpenChat(existingChat.id) }) { Text("Открыть чат") }
            }
        }
    )
}
