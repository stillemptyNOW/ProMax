package io.github.stillemptynow.promax

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Intentionally non-functional proposals embedded only in the real screenshot
 * build. Never imply that an attachment, story, archive or encryption exists.
 * No external images, identifiers, callbacks, network or live media playback. */
internal class CaptureDesignPreview(override val scene: OfflineDesignScene) : OfflineUiDesignPreview {
    @Composable override fun Content() {
        when (scene) {
            OfflineDesignScene.MEDIA -> MediaDesign()
            OfflineDesignScene.SECURITY -> SecurityDesign()
            OfflineDesignScene.PROFILE -> ProfileDesign()
            OfflineDesignScene.ROOMS -> ArchiveDesign()
        }
    }

    @Composable override fun RoomBadge(roomId: Long) = Unit

}

private val demoPanel = Color(0xff17171c)
private val demoTile = Color(0xff22222a)
private val demoAccent = Color(0xffc7b9ff)
private val demoMuted = Color(0xffb1b1bd)
private val demoBorder = Color(0xff33313d)

@Composable private fun PreviewPanel(title: String, description: String, body: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(20.dp)
    Column(Modifier.fillMaxWidth().background(demoPanel, shape).border(1.dp, demoBorder, shape).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp)) {
        Text(title, color = demoAccent, fontSize = 14.sp, fontWeight = FontWeight.Bold)
        Text(description, color = demoMuted, style = MaterialTheme.typography.bodySmall)
        body()
    }
}

@Composable private fun MediaTile(modifier: Modifier, title: String, caption: String, body: @Composable () -> Unit) {
    Column(modifier.background(demoTile, RoundedCornerShape(14.dp)).padding(8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        body()
        Text(title, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        Text(caption, color = demoMuted, fontSize = 10.sp, maxLines = 1)
    }
}

@Composable private fun SamplePhoto() {
    // Abstract synthetic artwork, not a purported photo uploaded by anyone.
    Canvas(Modifier.fillMaxWidth().height(58.dp).clip(RoundedCornerShape(9.dp))) {
        drawRect(Brush.verticalGradient(listOf(Color(0xff775aab), Color(0xffe6a47b))))
        drawCircle(Color(0xfff2d5a5), radius = size.height * 0.19f, center = Offset(size.width * 0.66f, size.height * 0.33f))
        val far = Path().apply {
            moveTo(0f, size.height); lineTo(0f, size.height * 0.69f)
            lineTo(size.width * 0.26f, size.height * 0.38f); lineTo(size.width * 0.55f, size.height * 0.69f)
            lineTo(size.width * 0.80f, size.height * 0.48f); lineTo(size.width, size.height * 0.71f)
            lineTo(size.width, size.height); close()
        }
        drawPath(far, Color(0xff3d385b))
        val near = Path().apply {
            moveTo(0f, size.height); lineTo(0f, size.height * 0.82f)
            lineTo(size.width * 0.34f, size.height * 0.65f); lineTo(size.width * 0.65f, size.height * 0.93f)
            lineTo(size.width, size.height * 0.72f); lineTo(size.width, size.height); close()
        }
        drawPath(near, Color(0xff222435))
    }
}

@Composable private fun SampleVideo() {
    Canvas(Modifier.fillMaxWidth().height(58.dp).clip(RoundedCornerShape(9.dp))) {
        drawRect(Brush.horizontalGradient(listOf(Color(0xff31535c), Color(0xff493568))))
        drawCircle(Color.White.copy(alpha = 0.17f), radius = size.height * 0.27f)
        val triangle = Path().apply {
            moveTo(center.x - 5.dp.toPx(), center.y - 7.dp.toPx())
            lineTo(center.x + 8.dp.toPx(), center.y)
            lineTo(center.x - 5.dp.toPx(), center.y + 7.dp.toPx())
            close()
        }
        drawPath(triangle, Color.White.copy(alpha = 0.72f))
    }
}

@Composable private fun SampleWaveform() {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.size(32.dp).background(Color(0xff372d54), CircleShape), contentAlignment = Alignment.Center) {
            Text("♪", color = demoAccent, fontSize = 19.sp)
        }
        Row(Modifier.weight(1f).height(30.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            listOf(8,14,9,20,26,17,7,10,23,29,17,9,14,26,22,10,18,26,11,8,18,7).forEachIndexed { index, h ->
                Box(Modifier.width(2.dp).height(h.dp).background(if (index < 10) demoAccent else Color(0xff585463), CircleShape))
            }
        }
        Text("0:18", fontSize = 11.sp, color = demoMuted)
    }
}

@Composable private fun MediaDesign() {
    PreviewPanel("Макет вложений · недоступно", "Визуальный пример: медиа не отправлены и не открываются.") {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            MediaTile(Modifier.weight(1f), "Фото", "Тестовый рисунок") { SamplePhoto() }
            MediaTile(Modifier.weight(1f), "Видео", "0:24 · без воспроизведения") { SampleVideo() }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            MediaTile(Modifier.weight(1f), "Стикер", "Графический макет") {
                Box(Modifier.fillMaxWidth().height(46.dp), contentAlignment = Alignment.Center) {
                    Text("🐱", fontSize = 32.sp)
                }
            }
            MediaTile(Modifier.weight(1f), "Файл", "Макет.pdf · 248 КБ") {
                Box(Modifier.fillMaxWidth().height(46.dp), contentAlignment = Alignment.CenterStart) {
                    Box(Modifier.size(width = 40.dp, height = 32.dp).background(Color(0xff413247), RoundedCornerShape(8.dp)),
                        contentAlignment = Alignment.Center) { Text("PDF", color = demoAccent, fontSize = 11.sp, fontWeight = FontWeight.Bold) }
                }
            }
        }
        MediaTile(Modifier.fillMaxWidth(), "Голосовое", "Статичная волна · не аудио") { SampleWaveform() }
    }
}

@Composable private fun SecurityDesign() {
    PreviewPanel("Макет · Шифрование не активно", "Это визуальный макет запроса согласия. Сквозное шифрование не запущено.") {
        Column(Modifier.fillMaxWidth().background(demoTile, RoundedCornerShape(14.dp)).padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Запрос на защищённый чат", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Text("Оба участника должны отдельно согласиться.", color = demoMuted, fontSize = 12.sp)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = {}, enabled = false, modifier = Modifier.weight(1f)) { Text("Отклонить") }
                Button(onClick = {}, enabled = false, modifier = Modifier.weight(1f)) { Text("Принять") }
            }
        }
        Column(Modifier.fillMaxWidth().background(demoTile, RoundedCornerShape(14.dp)).padding(10.dp)) {
            Text("Пропущенный звонок", color = Color(0xffffb1ae), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            Text("Пример карточки · перезвонить нельзя", color = demoMuted, fontSize = 11.sp)
        }
    }
}

@Composable private fun ProfileDesign() {
    PreviewPanel("Макет · Дополнительные поля", "Био, номер и истории ещё не подключены.") {
        Text("Доступные данные MAX показаны выше.",color=demoMuted,fontSize=12.sp)
    }
}

@Composable private fun ArchiveDesign() {
    PreviewPanel("Макет · Архив чатов", "Архив не подключён в этой сборке-примере.") {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(40.dp).background(Color(0xff373043), CircleShape), contentAlignment = Alignment.Center) {
                Text("↓", color = demoAccent, fontSize = 22.sp)
            }
            Column(Modifier.weight(1f)) {
                Text("Архив чатов", color = Color.White, fontWeight = FontWeight.SemiBold)
                Text("Не открывается в этом превью", color = demoMuted, fontSize = 11.sp)
            }
        }
    }
}
