package io.github.stillemptynow.promax

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

@Composable
internal fun ChatFolderBar(
    state: FolderState, tabs: List<ChatFolder>, selected: String?,
    archive: Boolean, selection: Set<Long>, choose: (String?) -> Unit, retry: () -> Unit, cancel: () -> Unit,
    move: (Boolean) -> Unit
) {
    if (selection.isNotEmpty()) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("Выбрано: ${selection.size}", Modifier.weight(1f), style = MaterialTheme.typography.labelLarge)
            val restore = selection.all { it in state.archived.orEmpty() }
            TextButton(onClick = { move(!restore) }, enabled = !state.saving) {
                Text(if (restore) "Вернуть" else "В архив")
            }
            TextButton(onClick = cancel) { Text("Отмена") }
        }
    } else if (archive) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { choose(null) }) { Text("Назад") }
            Text("Архив на устройстве", style = MaterialTheme.typography.titleSmall)
        }
    } else if (tabs.isNotEmpty()) {
        LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            item { FilterChip(selected == null, { choose(null) }, { Text("Все") }) }
            items(tabs, key = { it.id }) { tab ->
                FilterChip(selected == tab.id, { choose(tab.id) }, {
                    Text(tab.title, Modifier.widthIn(max = 168.dp), maxLines = 1, overflow = TextOverflow.Ellipsis)
                })
            }
        }
    }
    if (state.refreshing || state.saving) LinearProgressIndicator(Modifier.fillMaxWidth())
    if (state.failed || state.archiveError) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(when {
                state.archiveError && state.archived == null -> "Не удалось прочитать архив. Список чатов временно скрыт."
                state.archiveError -> "Архив не сохранён. Выберите чаты повторно."
                else -> "Не удалось загрузить папки MAX."
            }, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
            if (state.archived == null || state.failed) TextButton(onClick = retry) { Text("Повторить") }
        }
    }
    if (state.list.partial) Text("Часть папок скрыта: клиент поддерживает только выбор чатов и фильтры по типу.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}
