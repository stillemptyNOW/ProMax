package io.github.stillemptynow.promax

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

@Composable
internal fun NativeBadgeSettings(client:MaxClient,enabled:Boolean) {
    // No remembered badge label or persisted lease. Read the actual scoped state
    // from the reducer at least four times per second while this page is visible.
    var ticker by remember { mutableIntStateOf(0) }
    LaunchedEffect(client) { while(true) { delay(250); ticker++ } }
    @Suppress("UNUSED_VARIABLE") val redraw=ticker
    val status=client.badgeDisplay()
    ProMaxSectionTitle("Отдельная учётная запись ProMax")
    if (client.syntheticBadgeDemo) Text("Тестовые данные · без сети",color=MaterialTheme.colorScheme.onSurfaceVariant)
    ProMaxSettingToggle("Показывать значок ProMax",status.optedIn,enabled) { client.badgeConsent(it) }
    Text("По желанию. Настройка действует только в текущем сеансе. Номер телефона и контакты MAX не передаются.",style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
    if (status.ownConfirmed) BadgeStatusCard("Показ включён","Подтверждён запрос в текущем сеансе ProMax.")
    else Text(if(status.optedIn) "Ожидается отдельная авторизация ProMax" else "Значок скрыт",style=MaterialTheme.typography.titleMedium)
    if (status.relatedOwner!=null) {
        ProMaxSectionTitle("Разрешённая связь ProMax")
        BadgeStatusCard("Участник ProMax","Разрешение получено на короткий срок. Не является проверкой личности MAX.")
    }
    if (client.syntheticBadgeDemo && status.optedIn && !status.ownConfirmed)
        OutlinedButton(onClick=client::badgeFixtureConfirm,modifier=Modifier.fillMaxWidth()) { Text("Подтвердить в тестовом сеансе") }
    Text("Значок не означает доверие, онлайн-статус или сквозное шифрование.",style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun BadgeStatusCard(title:String,detail:String) {
    val shape=RoundedCornerShape(14.dp)
    Row(Modifier.fillMaxWidth().clip(shape).background(MaterialTheme.colorScheme.surface)
        .border(1.dp,Color(0xff343438),shape).padding(12.dp),verticalAlignment=Alignment.CenterVertically,
        horizontalArrangement=Arrangement.spacedBy(12.dp)) {
        Image(painterResource(R.drawable.fox),null,Modifier.size(36.dp).clip(RoundedCornerShape(8.dp)))
        Column(Modifier.weight(1f),verticalArrangement=Arrangement.spacedBy(4.dp)) {
            Text(title,fontWeight=FontWeight.SemiBold)
            Text(detail,style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
