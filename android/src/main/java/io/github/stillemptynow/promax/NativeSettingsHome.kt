package io.github.stillemptynow.promax

import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal fun nativeSettingsSearchMatches(query:String, text:String):Boolean =
    query.trim().split(Regex("\\s+")).filter { it.isNotBlank() }
        .all { text.contains(it,ignoreCase=true) }

private enum class SettingsPage(
    val title:String,
    val detail:String,
    val keywords:String,
    val symbol:ImageVector,
    val tint:Color
) {
    Profile("Мой профиль","Аккаунт MAX","ID дата регистрации",Icons.Default.Person,Color(0xff3d4d70)),
    Confirmations("Подтверждения","Первое сообщение, звонки","защита чаты и звонки безопасность",Icons.Default.Lock,Color(0xff285c96)),
    Notifications("Уведомления","Фоновое соединение, оповещения","звук фон доставка уведомлений",Icons.Default.Notifications,Color(0xff9d4540)),
    Chats("Чаты","Приветствие и прочтение","приветствие сообщения отметки прочтение приватность",Icons.Default.Email,Color(0xff286b52)),
    Appearance("Оформление","Тема, OLED Black","тёмная темная клавиатура",Icons.Default.Settings,Color(0xff564375)),
    Transfer("Настройки по ссылке","Экспорт и импорт","перенос данных настройки ссылка",Icons.Default.Share,Color(0xff366384)),
    Website("Сайт ProMax","Информация о проекте","проект",Icons.Default.Info,Color(0xff535765));

    fun matches(query:String)=nativeSettingsSearchMatches(query,"$title $detail $keywords")
}

/**
 * Native settings routes reuse the existing encrypted settings save and profile
 * controls. No fabricated MAX account list, QR link, or server privacy settings.
 */
@Composable
internal fun NativeSettingsHome(
    client:MaxClient,
    current:NativeSettingsPatch,
    busy:Boolean,
    onOpenProfile:()->Unit,
    onOpenWebsite:()->Unit,
    onApply:(NativeSettingsPatch,()->Unit)->Unit,
    modifier:Modifier=Modifier
) {
    var page by remember(client.self) { mutableStateOf<SettingsPage?>(null) }
    var query by remember(client.self) { mutableStateOf("") }
    val searching = query.isNotBlank()
    BackHandler(enabled=page != null && !busy) { page = null }

    Column(modifier.fillMaxWidth(),verticalArrangement=Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min=48.dp),verticalAlignment=Alignment.CenterVertically) {
            if (page != null) {
                IconButton(onClick={ page=null },enabled=!busy,modifier=Modifier.size(48.dp)) {
                    Icon(Icons.Default.ArrowBack,"Назад",modifier=Modifier.size(22.dp))
                }
            }
            ProMaxPageTitle(page?.title ?: "Настройки",Modifier.weight(1f))
        }
        // Keep the title fixed; independent scroll state for each actual route.
        key(page) {
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()),
                verticalArrangement=Arrangement.spacedBy(8.dp)) {
                when(page) {
                    null -> {
                        ProMaxCompactSearch(query,{query=it},"Поиск в настройках",Modifier.fillMaxWidth())
                        if (SettingsPage.Profile.matches(query) && client.self > 0) {
                            SettingsProfileHero(client,onOpenProfile)
                        }
                        SettingsGroup("Общение",
                            listOf(SettingsPage.Confirmations,SettingsPage.Notifications,SettingsPage.Chats,SettingsPage.Appearance)
                                .filter { it.matches(query) },current.appearance) { page=it }
                        SettingsGroup("Данные и приложение",
                            listOf(SettingsPage.Transfer,SettingsPage.Website).filter { it.matches(query) }) {
                                if (it == SettingsPage.Website) onOpenWebsite() else page=it
                        }
                        if (!searching) {
                            Row(Modifier.fillMaxWidth().padding(horizontal=10.dp,vertical=9.dp),
                                horizontalArrangement=Arrangement.Center,verticalAlignment=Alignment.CenterVertically) {
                                Image(painterResource(R.drawable.fox),null,Modifier.size(20.dp))
                                Spacer(Modifier.width(8.dp))
                                Text("ProMax 0.1.0 Beta",style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        if (searching && SettingsPage.entries.none { it.matches(query) && (it != SettingsPage.Profile || client.self > 0) }) {
                            ProMaxState("Ничего не найдено","Попробуйте другое слово.")
                        }
                    }
                    SettingsPage.Confirmations -> {
                        ProMaxSectionTitle("Локальная защита")
                        ProMaxSettingToggle("Подтверждать первое сообщение",current.confirmFirst ?: true,!busy) {
                            onApply(NativeSettingsPatch(confirmFirst=it)) {}
                        }
                        ProMaxDivider()
                        ProMaxSettingToggle("Подтверждать звонки",current.confirmCalls ?: true,!busy) {
                            onApply(NativeSettingsPatch(confirmCalls=it)) {}
                        }
                        SettingsFootnote("Защита от случайных действий. Подтверждение звонков относится к набору номера. Это не настройки приватности MAX.")
                    }
                    SettingsPage.Chats -> {
                        ProMaxSectionTitle("Приветствие")
                        ProMaxSettingToggle("Приветственный стикер",current.showGreeting ?: false,!busy) {
                            onApply(NativeSettingsPatch(showGreeting=it)) {}
                        }
                        SettingsFootnote("Приветствие добавляется в черновик, не отправляется автоматически.")
                        if (client.self > 0) {
                            var receiptSettingError by remember(client.self) { mutableStateOf(false) }
                            ProMaxSectionTitle("Приватность")
                            ProMaxSettingToggle("Не отправлять отметки о прочтении",client.antiRead,
                                !busy && !client.busy && client.stage == Stage.READY) {
                                receiptSettingError = !client.changeAntiRead(it)
                            }
                            SettingsFootnote("Действует для этого аккаунта в ProMax. Не меняет настройки других клиентов MAX.")
                            ProMaxDivider()
                            ProMaxSettingToggle("Сохранять удалённые собеседником",false,false) {}
                            SettingsFootnote("Пока недоступно: нужна проверка защищённых чатов, сроков хранения и шифротекста. Удалённые записи не сохраняются в чате.")
                            SettingsFootnote("Удаление в MAX сейчас доступно только для обычных собственных текстов, подтверждённых в этом сеансе ProMax.")
                            if (receiptSettingError) SettingsFootnote("Настройку не удалось сохранить. Отметки пока отключены; после перезапуска проверьте настройку.")
                        }
                    }
                    SettingsPage.Appearance -> {
                        ProMaxSectionTitle("Тема")
                        Row(Modifier.fillMaxWidth(),horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                            FilterChip(selected=current.appearance == NativeAppearance.dark,
                                onClick={ onApply(NativeSettingsPatch(appearance=NativeAppearance.dark)) {} },
                                label={ Text("Тёмное") },enabled=!busy,modifier=Modifier.weight(1f).heightIn(min=48.dp))
                            FilterChip(selected=current.appearance == NativeAppearance.oled,
                                onClick={ onApply(NativeSettingsPatch(appearance=NativeAppearance.oled)) {} },
                                label={ Text("OLED Black") },enabled=!busy,modifier=Modifier.weight(1f).heightIn(min=48.dp))
                        }
                        if (current.appearance == NativeAppearance.oled)
                            SettingsFootnote("OLED Black использует чёрный фон. Цвет клавиатуры задаётся выбранной клавиатурой и настройками Android.")
                    }
                    SettingsPage.Notifications -> SettingsNotifications(client)
                    SettingsPage.Transfer -> NativeSettingsTransfer(
                        current=current,busy=busy,onApply=onApply,alwaysExpanded=true
                    )
                    SettingsPage.Profile,SettingsPage.Website -> Unit // External destination callbacks only.
                }
            }
        }
    }
}

@Composable
private fun SettingsProfileHero(client:MaxClient,onOpenProfile:()->Unit) {
    val name=client.names[client.self]?.trim()?.takeIf { it.isNotEmpty() }
    val title=name ?: "Мой профиль"
    Column(Modifier.fillMaxWidth().heightIn(min=48.dp)
        .clickable(role=Role.Button,onClick=onOpenProfile)
        .semantics { contentDescription = "Мой профиль MAX · ID ${client.self}" }
        .padding(horizontal=12.dp,vertical=8.dp),
        horizontalAlignment=Alignment.CenterHorizontally,verticalArrangement=Arrangement.spacedBy(4.dp)) {
        ProMaxAvatar(client.self,title,76.dp)
        Text(title,style=MaterialTheme.typography.titleLarge,fontWeight=FontWeight.SemiBold,textAlign=TextAlign.Center)
        Text("Мой профиль MAX · ID ${client.self}",style=MaterialTheme.typography.bodySmall,
            color=MaterialTheme.colorScheme.onSurfaceVariant,textAlign=TextAlign.Center)
    }
}

@Composable
private fun SettingsGroup(title:String,rows:List<SettingsPage>,appearance:NativeAppearance?=null,onSelect:(SettingsPage)->Unit) {
    if (rows.isEmpty()) return
    ProMaxSectionTitle(title)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(17.dp))
        .background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
        rows.forEachIndexed { index,item ->
            if (index>0) ProMaxDivider(Modifier.padding(start=56.dp,end=12.dp))
            Row(Modifier.fillMaxWidth().heightIn(min=56.dp)
                .clickable(role=Role.Button) { onSelect(item) }.padding(horizontal=12.dp,vertical=6.dp),
                horizontalArrangement=Arrangement.spacedBy(12.dp),verticalAlignment=Alignment.CenterVertically) {
                Box(Modifier.size(32.dp).background(item.tint,RoundedCornerShape(8.dp)),contentAlignment=Alignment.Center) {
                    Icon(item.symbol,null,tint=Color.White,modifier=Modifier.size(18.dp))
                }
                Column(Modifier.weight(1f),verticalArrangement=Arrangement.spacedBy(2.dp)) {
                    Text(item.title,fontSize=16.sp,lineHeight=20.sp,fontWeight=FontWeight.Medium)
                    val detail = if (item == SettingsPage.Appearance && appearance != null)
                        "Тема: " + (if (appearance == NativeAppearance.oled) "OLED Black" else "Тёмное")
                    else item.detail
                    Text(detail,fontSize=12.sp,lineHeight=16.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Icon(Icons.Default.KeyboardArrowRight,null,modifier=Modifier.size(20.dp),tint=MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun SettingsNotifications(client:MaxClient) {
    var requestedAccount by remember(client.self) { mutableStateOf<Long?>(null) }
    var notice by remember(client.self) { mutableStateOf<String?>(null) }
    val isPreview = LocalContext.current.applicationContext is OfflineUiSnapshotSource
    val canChange = client.stage == Stage.READY && client.self > 0 && !isPreview
    fun change(enabled:Boolean) {
        if (!canChange) return
        client.changeAlerts(enabled)
        notice = if (enabled && !client.alerts) "Не удалось запустить фоновое соединение." else null
    }
    val requestAlerts=rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val requested=requestedAccount
        requestedAccount=null
        if (requested == client.self && canChange) {
            if (granted) change(true)
            else notice="Разрешите уведомления в настройках Android."
        }
    }
    ProMaxSectionTitle("Доставка уведомлений")
    ProMaxSettingToggle("Фоновое соединение и оповещения",client.alerts,canChange && requestedAccount==null) { enabled ->
        if (!enabled) change(false)
        else if (Build.VERSION.SDK_INT >= 33) {
            requestedAccount=client.self
            requestAlerts.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        } else change(true)
    }
    SettingsFootnote("ProMax использует фоновое соединение с MAX, которое можно отключить. Звук и разрешения задаются в настройках Android.")
    notice?.let { SettingsFootnote(it) }
}

@Composable
private fun SettingsFootnote(text:String) {
    Text(text,Modifier.fillMaxWidth().padding(vertical=4.dp),style=MaterialTheme.typography.bodySmall,
        color=MaterialTheme.colorScheme.onSurfaceVariant)
}
