package io.github.stillemptynow.promax

import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private enum class SettingsPage(
    val title:String,
    val detail:String,
    val keywords:String,
    val symbol:ImageVector,
    val tint:Color
) {
    Profile("Мой профиль","Аккаунт MAX","ID дата регистрации",Icons.Default.Person,Color(0xffd3415a)),
    Confirmations("Подтверждения","Первое сообщение, звонки","защита чаты и звонки безопасность",Icons.Default.Lock,Color(0xff59647b)),
    Notifications("Уведомления","Фоновое соединение, оповещения","звук фон доставка уведомлений",Icons.Default.Notifications,Color(0xffd94348)),
    Chats("Чаты","Приветствие и прочтение","приветствие сообщения отметки прочтение приватность",Icons.Default.Email,Color(0xff168572)),
    Appearance("Оформление","Тема и порядок вкладок","тёмная темная клавиатура OLED Black таббар вкладки",Icons.Default.Settings,Color(0xff605cdc)),
    Badge("Значок ProMax","По желанию","лиса значок связь участник",Icons.Default.Info,Color(0xff535765)),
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
    onOpenProfile:(ContactProfileRoute)->Unit,
    onNestedChange:(Boolean)->Unit,
    tabOrder:List<Int>,
    onOrderChange:(List<Int>)->Unit,
    onOpenWebsite:()->Unit,
    onApply:(NativeSettingsPatch,()->Unit)->Unit,
    modifier:Modifier=Modifier
) {
    val history = remember(client.self) { mutableStateListOf<SettingsRoute>() }
    val route = history.lastOrNull()
    val page = (route as? SettingsRoute.Page)?.item
    var query by remember(client.self) { mutableStateOf("") }
    val homeScroll = rememberScrollState()
    var heroHeight by remember { mutableIntStateOf(0) }
    val compact by remember { derivedStateOf { heroHeight > 0 && homeScroll.value >= heroHeight } }
    val owner = client.self
    val profileEnabled = owner > 0 && client.stage == Stage.READY && !client.busy
    fun openOwnProfile() {
        if (owner == client.self && profileEnabled) client.captureProfile(owner)?.let(onOpenProfile)
    }
    val knownName = if (profileEnabled) client.names[client.self]?.trim()?.takeIf(String::isNotEmpty) else null
    val context = LocalContext.current
    val version = remember(context) { runCatching {
        @Suppress("DEPRECATION")
        context.packageManager.getPackageInfo(context.packageName,0).versionName
    }.getOrNull().orEmpty() }
    fun back() {
        if (history.isNotEmpty() && !busy) {
            if (history.removeAt(history.lastIndex) === SettingsRoute.Search) query = ""
        }
    }
    fun select(item:SettingsPage) {
        when (item) {
            SettingsPage.Profile -> openOwnProfile()
            SettingsPage.Website -> onOpenWebsite()
            else -> history.add(SettingsRoute.Page(item))
        }
    }
    val reportNested by rememberUpdatedState(onNestedChange)
    SideEffect { reportNested(route != null) }
    BackHandler(enabled=route != null) { back() }

    Column(modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().heightIn(min=48.dp),verticalAlignment=Alignment.CenterVertically) {
            if (route != null)
                IconButton(onClick=::back,enabled=!busy,modifier=Modifier.size(48.dp)) {
                    Icon(Icons.Default.ArrowBack,"Назад",modifier=Modifier.size(22.dp))
                }
            else Spacer(Modifier.size(48.dp))
            Box(Modifier.weight(1f),contentAlignment=Alignment.Center) {
                if (compact && route == null && profileEnabled) {
                    Row(Modifier.heightIn(min=48.dp).clip(CircleShape)
                        .clickable(role=Role.Button,onClick=::openOwnProfile).padding(horizontal=10.dp),
                        horizontalArrangement=Arrangement.spacedBy(6.dp),verticalAlignment=Alignment.CenterVertically) {
                        IdentityMark(knownName,compact=true)
                        Text(knownName ?: "Мой профиль",fontSize=15.sp,fontWeight=FontWeight.SemiBold,
                            maxLines=1,overflow=TextOverflow.Ellipsis)
                    }
                } else {
                    val title = when(route) {
                        SettingsRoute.Search -> "Поиск в настройках"
                        SettingsRoute.Brand -> "ProMax"
                        else -> page?.title ?: "Настройки"
                    }
                    Text(title,Modifier.semantics { heading() },fontSize=17.sp,fontWeight=FontWeight.SemiBold,
                        textAlign=TextAlign.Center,maxLines=2,overflow=TextOverflow.Ellipsis)
                }
            }
            if (route == null)
                IconButton(onClick={ history.add(SettingsRoute.Search) },modifier=Modifier.size(48.dp)) {
                    Box(Modifier.size(40.dp).background(Color(0xff242428),CircleShape)
                        .border(1.dp,Color(0xff404045),CircleShape),contentAlignment=Alignment.Center) {
                        Icon(Icons.Default.Search,"Поиск в настройках",modifier=Modifier.size(20.dp))
                    }
                }
            else Spacer(Modifier.size(48.dp))
        }
        // Keep the landing position while a real settings route is open.
        key(route) {
            val scroll = if (route == null) homeScroll else rememberScrollState()
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(scroll).padding(horizontal=4.dp,vertical=5.dp),
                verticalArrangement=Arrangement.spacedBy(12.dp)) {
                if (route == SettingsRoute.Search) {
                    ProMaxCompactSearch(query,{query=it},"Найти настройку",Modifier.fillMaxWidth())
                    val results = SettingsPage.entries.filter { (it != SettingsPage.Profile || profileEnabled) && it.matches(query) }
                    if (results.isEmpty()) ProMaxState("Ничего не найдено","Попробуйте другое слово.")
                    else SettingsGroup(results,showDetails=true,onSelect=::select)
                } else if (route == SettingsRoute.Brand) {
                    SettingsBrandRow(version,onClick=null)
                    SettingsGroup(listOf(SettingsPage.Appearance,SettingsPage.Badge,SettingsPage.Transfer,SettingsPage.Website),onSelect=::select)
                } else when(page) {
                    null -> {
                        SettingsProfileHero(knownName,owner,profileEnabled,::openOwnProfile,
                            Modifier.onSizeChanged { heroHeight=it.height })
                        if (profileEnabled)
                            SettingsGroup(listOf(SettingsPage.Profile),onSelect=::select)
                        SettingsBrandRow(version) { history.add(SettingsRoute.Brand) }
                        SettingsGroup(listOf(SettingsPage.Notifications,SettingsPage.Confirmations,SettingsPage.Chats,SettingsPage.Appearance),
                            onSelect=::select)
                        SettingsGroup(listOf(SettingsPage.Transfer),onSelect=::select)
                        Spacer(Modifier.height(8.dp))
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
                            SettingsFootnote("Удалённые собеседником сообщения не сохраняются на этом устройстве.")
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
                        ProMaxSectionTitle("Порядок вкладок")
                        TabOrderControls(tabOrder,!busy,onOrderChange)
                    }
                    SettingsPage.Badge -> NativeBadgeSettings(client,profileEnabled && !busy)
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

private sealed interface SettingsRoute {
    data object Search: SettingsRoute
    data object Brand: SettingsRoute
    data class Page(val item:SettingsPage): SettingsRoute
}

private val rowShape = RoundedCornerShape(17.dp)
private val groupColor = Color(0xff19191b)

@Composable
private fun IdentityMark(name:String?,compact:Boolean=false) {
    val size=if (compact) 24.dp else 64.dp
    Box(Modifier.size(size).background(Color(0xff30343b),CircleShape)
        .border(1.dp,Color(0xff52565f),CircleShape),contentAlignment=Alignment.Center) {
        if (name == null) Icon(Icons.Default.Person,null,tint=Color.White,modifier=Modifier.size(if (compact) 14.dp else 28.dp))
        else Text(settingsInitials(name),color=Color.White,fontWeight=FontWeight.SemiBold,
            fontSize=if (compact) 11.sp else 24.sp,maxLines=1)
    }
}

@Composable
private fun SettingsProfileHero(name:String?,self:Long,enabled:Boolean,onOpenProfile:()->Unit,modifier:Modifier=Modifier) {
    Column(modifier.fillMaxWidth().heightIn(min=48.dp)
        .clickable(enabled=enabled,role=Role.Button,onClick=onOpenProfile)
        .semantics { contentDescription=if (enabled) "Мой профиль MAX · ID $self" else "Аккаунт MAX недоступен" }
        .padding(horizontal=12.dp,vertical=4.dp),
        horizontalAlignment=Alignment.CenterHorizontally,verticalArrangement=Arrangement.spacedBy(3.dp)) {
        IdentityMark(name)
        Row(verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(3.dp)) {
            Text(name ?: "Мой профиль",fontSize=20.sp,fontWeight=FontWeight.SemiBold,
                textAlign=TextAlign.Center,maxLines=2,overflow=TextOverflow.Ellipsis)
            if (enabled) Icon(Icons.Default.KeyboardArrowRight,null,modifier=Modifier.size(14.dp))
        }
        Text(if (enabled) "MAX · ID $self" else "Аккаунт MAX недоступен",fontSize=14.sp,
            color=MaterialTheme.colorScheme.onSurfaceVariant,textAlign=TextAlign.Center)
    }
}

@Composable
private fun SettingsBrandRow(version:String,onClick:(()->Unit)?) {
    Row(Modifier.fillMaxWidth().clip(rowShape).background(groupColor)
        .then(if (onClick!=null) Modifier.clickable(role=Role.Button,onClick=onClick) else Modifier)
        .heightIn(min=48.dp).padding(horizontal=12.dp,vertical=5.dp),
        horizontalArrangement=Arrangement.spacedBy(12.dp),verticalAlignment=Alignment.CenterVertically) {
        Image(painterResource(R.drawable.fox),null,modifier=Modifier.size(28.dp).clip(RoundedCornerShape(7.dp)))
        Text("ProMax",Modifier.weight(1f),fontSize=17.sp,fontWeight=FontWeight.Medium)
        if (version.isNotEmpty()) Text(version,fontSize=13.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
        if (onClick!=null) SettingsChevron()
    }
}

@Composable
private fun SettingsChevron() = Icon(Icons.Default.KeyboardArrowRight,null,
    modifier=Modifier.size(16.dp),tint=Color(0xff88888f))

@Composable
private fun SettingsGroup(rows:List<SettingsPage>,showDetails:Boolean=false,onSelect:(SettingsPage)->Unit) {
    Column(Modifier.fillMaxWidth().clip(rowShape).background(groupColor)) {
        rows.forEachIndexed { index,item ->
            if (index>0) ProMaxDivider(Modifier.padding(start=52.dp))
            Row(Modifier.fillMaxWidth().clickable(role=Role.Button) { onSelect(item) }
                .heightIn(min=48.dp).padding(horizontal=12.dp,vertical=5.dp),
                horizontalArrangement=Arrangement.spacedBy(12.dp),verticalAlignment=Alignment.CenterVertically) {
                Box(Modifier.size(28.dp).background(item.tint,RoundedCornerShape(7.dp)),contentAlignment=Alignment.Center) {
                    Icon(item.symbol,null,tint=Color.White,modifier=Modifier.size(16.dp))
                }
                Column(Modifier.weight(1f)) {
                    Text(item.title,fontSize=17.sp,lineHeight=22.sp)
                    if (showDetails || item == SettingsPage.Profile)
                        Text(item.detail,fontSize=13.sp,lineHeight=17.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
                }
                SettingsChevron()
            }
        }
    }
}

@Composable
private fun TabOrderControls(order:List<Int>,enabled:Boolean,onChange:(List<Int>)->Unit) {
    Column(Modifier.fillMaxWidth().clip(rowShape).background(groupColor)) {
        order.forEachIndexed { index,id ->
            if (index>0) ProMaxDivider(Modifier.padding(start=12.dp))
            Row(Modifier.fillMaxWidth().heightIn(min=48.dp).padding(start=12.dp,end=2.dp),
                verticalAlignment=Alignment.CenterVertically) {
                val label=NativeHomeTabs.labels[id]
                Text(label,Modifier.weight(1f),fontSize=16.sp)
                IconButton(enabled=enabled && index>0,onClick={ onChange(NativeHomeTabs.move(order,index,-1)) }) {
                    Icon(Icons.Default.KeyboardArrowUp,"Выше: $label",modifier=Modifier.size(20.dp))
                }
                IconButton(enabled=enabled && index<order.lastIndex,onClick={ onChange(NativeHomeTabs.move(order,index,1)) }) {
                    Icon(Icons.Default.KeyboardArrowDown,"Ниже: $label",modifier=Modifier.size(20.dp))
                }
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
