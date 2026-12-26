package io.github.stillemptynow.promax

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

// No network calls, no persistence of pasted links. The caller applies only
// the typed patch to these settings and invokes done after a successful write.
@Composable
internal fun NativeSettingsTransfer(
    current: NativeSettingsPatch,
    busy: Boolean,
    onApply: (NativeSettingsPatch, () -> Unit) -> Unit,
    alwaysExpanded: Boolean = false
) {
    val context = LocalContext.current
    val clipboard = remember(context) { context.getSystemService(ClipboardManager::class.java) }
    var opened by remember { mutableStateOf(false) }
    var exported by remember { mutableStateOf("") }
    var input by remember { mutableStateOf("") }
    var preview by remember { mutableStateOf<NativeSettingsPreview?>(null) }
    var previewBaseline by remember { mutableStateOf<NativeSettingsPatch?>(null) }
    var confirm by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }

    fun invalidatePreview() {
        preview = null
        previewBaseline = null
        confirm = false
    }
    LaunchedEffect(current) {
        exported = ""
        if (preview != null || confirm) {
            invalidatePreview()
            status = "Настройки изменились. Проверьте ссылку повторно."
        }
    }

    if (!alwaysExpanded) TextButton(onClick = {
        opened = !opened
        if (!opened) { exported = ""; input = ""; invalidatePreview(); status = null }
    }, enabled = !busy) {
        Text(if (opened) "Закрыть перенос настроек" else "Настройки по ссылке")
    }

    if (!alwaysExpanded && !opened) return
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp),verticalArrangement=Arrangement.spacedBy(12.dp)) {
            Text("Экспорт",style=MaterialTheme.typography.titleMedium)
            Text("В ссылку входят только приветствие, подтверждения отправки и звонков, а также оформление. Она создаётся локально, без аккаунтов, сообщений, паролей и ключей.")
            Button(onClick={
                runCatching { NativeSettingsLink.encode(current) }
                    .onSuccess { exported=it; status=null }
                    .onFailure { status="Не удалось создать ссылку." }
            },enabled=!busy) { Text("Создать ссылку") }

            if (exported.isNotEmpty()) {
                Text(exported,maxLines=5,overflow=TextOverflow.Ellipsis,style=MaterialTheme.typography.bodySmall)
                TextButton(onClick = {
                    clipboard?.setPrimaryClip(ClipData.newPlainText("ProMax settings",exported))
                    status = if (clipboard != null) "Ссылка скопирована." else "Буфер обмена недоступен."
                },enabled=!busy) { Text("Скопировать ссылку") }
                TextButton(onClick={
                    runCatching {
                        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                            type="text/plain"
                            putExtra(Intent.EXTRA_TEXT,exported)
                        },"Поделиться ссылкой ProMax"))
                    }.onFailure { status="Не удалось открыть меню отправки." }
                },enabled=!busy) { Text("Поделиться ссылкой") }
            }

            HorizontalDivider()
            Text("Импорт",style=MaterialTheme.typography.titleMedium)
            OutlinedTextField(value=input,onValueChange={
                if (it.toByteArray().size <= NativeSettingsLink.MAX_LENGTH) {
                    input=it; invalidatePreview(); status=null
                } else { invalidatePreview(); status="Ссылка слишком длинная." }
            },modifier=Modifier.fillMaxWidth(),label={Text("Вставьте ссылку ProMax")},minLines=2,maxLines=5,enabled=!busy)
            TextButton(onClick={
                val text = runCatching { clipboard?.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString() }.getOrNull()
                if (text != null && text.toByteArray().size <= NativeSettingsLink.MAX_LENGTH) {
                    input=text; invalidatePreview(); status=null
                } else { invalidatePreview(); status="В буфере нет допустимой ссылки." }
            },enabled=!busy) { Text("Вставить из буфера") }
            Button(onClick={
                runCatching { NativeSettingsLink.preview(input,supportedAppearances=NativeAppearance.androidSupported) }
                    .onSuccess { preview=it; previewBaseline=current; status=null }
                    .onFailure { invalidatePreview(); status="Ссылка недействительна или не поддерживается. Короткие серверные и полные старые ссылки Flutter не загружаются." }
            },enabled=!busy && input.isNotBlank()) { Text("Проверить ссылку") }

            preview?.takeIf { previewBaseline == current }?.let { review ->
                HorizontalDivider()
                Text("Что изменится",style=MaterialTheme.typography.titleMedium)
                review.patch.showGreeting?.let { SettingChange("Приветствие",current.showGreeting,it) }
                review.patch.confirmFirst?.let { SettingChange("Подтверждать первое сообщение",current.confirmFirst,it) }
                review.patch.confirmCalls?.let { SettingChange("Подтверждать звонки",current.confirmCalls,it) }
                review.patch.appearance?.let { AppearanceChange(current.appearance,it) }
                if ("appearance" in review.skipped) Text("Оформление не изменится: Android поддерживает тёмный и OLED-режимы.")
                Button(onClick={ if (previewBaseline == current) confirm=true },enabled=!busy) { Text("Применить настройки") }
            }
            status?.let { Text(it,style=MaterialTheme.typography.bodyMedium) }
        }
    }

    if (confirm && previewBaseline == current && preview != null) AlertDialog(
        onDismissRequest={confirm=false},
        title={Text("Применить показанные настройки?")},
        text={Text("Изменятся только показанные параметры. Остальные данные останутся без изменений.")},
        confirmButton={TextButton(enabled=!busy,onClick={
            val patch = preview?.patch
            if (!busy && patch != null && previewBaseline == current) {
                // Invalidate before invoking the asynchronous save. Its own
                // settings-change event is not a stale preview.
                invalidatePreview()
                status = null
                onApply(patch) { input=""; status="Настройки применены." }
            } else {
                invalidatePreview()
                status = "Настройки изменились. Проверьте ссылку повторно."
            }
        }) {Text("Применить")}},
        dismissButton={TextButton(onClick={confirm=false}){Text("Отмена")}}
    )
}

@Composable
private fun SettingChange(label:String,before:Boolean?,after:Boolean) {
    Column {
        Text(label,style=MaterialTheme.typography.bodyMedium)
        Text(settingValue(before)+" → "+settingValue(after),style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun AppearanceChange(before:NativeAppearance?,after:NativeAppearance) {
    Column {
        Text("Оформление",style=MaterialTheme.typography.bodyMedium)
        Text((before?.androidTitle() ?: "Не задано")+" → "+after.androidTitle(),style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

private fun settingValue(value:Boolean?) = when(value) { true -> "Включено"; false -> "Выключено"; null -> "Не задано" }
