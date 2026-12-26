package io.github.stillemptynow.promax

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.util.Locale

private fun displayedTime(ms: Long): String {
    val seconds = ms.coerceIn(0L, 86_400_000L) / 1000
    return String.format(Locale.ROOT, "%d:%02d", seconds/60, seconds%60)
}

/** The supplied preview must come from an explicitly authorized real capture.
 * No recording, permission request or network access occurs in these cards. */
@Composable
internal fun NativeCircleCaptureCard(
    elapsedMs: Long,
    locked: Boolean,
    preview: (@Composable () -> Unit)?,
    onFlip: (() -> Unit)?,
    onTorch: (() -> Unit)?,
    onCancel: () -> Unit,
    onStop: (() -> Unit)?,
) {
    val ring = MaterialTheme.colorScheme.primary
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(248.dp), contentAlignment = Alignment.Center) {
            Box(Modifier.fillMaxSize().clip(CircleShape).background(Color.Black), contentAlignment = Alignment.Center) {
                preview?.invoke()
            }
            Canvas(Modifier.fillMaxSize()) {
                val stroke = 4.dp.toPx()
                val inset = stroke/2
                val arcSize = Size(size.width-stroke, size.height-stroke)
                drawArc(Color.Gray, -90f, 360f, false, Offset(inset,inset), arcSize, style = Stroke(stroke))
                drawArc(ring, -90f, (elapsedMs.coerceIn(0L,60_000L)/60_000f)*360,
                    false, Offset(inset,inset), arcSize, style = Stroke(stroke, cap=StrokeCap.Round))
            }
            Text(displayedTime(elapsedMs), Modifier.align(Alignment.BottomCenter).padding(10.dp)
                .background(Color.Black.copy(alpha=0.7f), CircleShape).padding(horizontal=10.dp, vertical=4.dp),
                color=Color.White)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            TextButton(onClick={ onFlip?.invoke() }, enabled=preview != null && onFlip != null) { Text("Перевернуть") }
            TextButton(onClick={ onTorch?.invoke() }, enabled=preview != null && onTorch != null) { Text("Вспышка") }
            TextButton(onClick=onCancel) { Text("Отмена") }
            TextButton(onClick={ onStop?.invoke() }, enabled=preview != null && onStop != null) { Text("Стоп") }
        }
        Text(if (locked) "Запись закреплена" else "Влево — отменить · вверх — закрепить",
            style=MaterialTheme.typography.labelSmall)
    }
}

@Composable
internal fun NativeVoiceMessageCard(
    durationMs: Long, waveform: List<Float>, progress: Float, playing: Boolean,
    onPlayPause: (() -> Unit)?, onTranscript: (() -> Unit)?
) {
    val theme=MaterialTheme.colorScheme
    val p=if (progress.isFinite()) progress.coerceIn(0f,1f) else 0f
    Row(Modifier.border(1.dp, theme.outlineVariant, RoundedCornerShape(18.dp)).padding(8.dp),
        verticalAlignment=Alignment.CenterVertically, horizontalArrangement=Arrangement.spacedBy(8.dp)) {
        FilledTonalButton(onClick={ onPlayPause?.invoke() }, enabled=onPlayPause != null,
            contentPadding=PaddingValues(0.dp), modifier=Modifier.size(44.dp)) { Text(if (playing) "Ⅱ" else "▶") }
        Column {
            if (waveform.isEmpty()) Text("Волна недоступна", style=MaterialTheme.typography.labelSmall)
            else Canvas(Modifier.width(112.dp).height(28.dp)) {
                val bars=waveform.take(160)
                val step=size.width/bars.size
                bars.forEachIndexed { index, value ->
                    val level=if (value.isFinite()) value.coerceIn(0f,1f) else 0f
                    val h=(size.height*level).coerceAtLeast(2.dp.toPx())
                    drawRoundRect(if (index.toFloat()/bars.size < p) theme.primary else theme.outline,
                        Offset(index * step,(size.height-h)/2), Size((step-2.dp.toPx()).coerceAtLeast(1f),h),
                        cornerRadius=CornerRadius(2f))
                }
            }
            Text(displayedTime(durationMs),style=MaterialTheme.typography.labelSmall,color=theme.onSurfaceVariant)
        }
        if (onTranscript != null) TextButton(onClick=onTranscript) { Text("Текст") }
    }
}

@Composable
internal fun NativeMediaFileCard(
    filename: String, byteCount: Long?, timestamp: String?, progress: Float?, onOpen: (() -> Unit)?
) {
    val theme=MaterialTheme.colorScheme
    OutlinedCard(onClick={ onOpen?.invoke() }, enabled=onOpen!=null, shape=RoundedCornerShape(16.dp)) {
        Row(Modifier.padding(10.dp),verticalAlignment=Alignment.CenterVertically,
            horizontalArrangement=Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(44.dp).clip(CircleShape).background(theme.primaryContainer),contentAlignment=Alignment.Center) {
                Text(filename.substringAfterLast('.', "FILE").uppercase(Locale.ROOT).take(4),color=theme.onPrimaryContainer,
                    style=MaterialTheme.typography.labelMedium)
            }
            Column(Modifier.weight(1f, fill=false),verticalArrangement=Arrangement.spacedBy(4.dp)) {
                Text(filename,maxLines=1,overflow=TextOverflow.Ellipsis,style=MaterialTheme.typography.bodyMedium)
                if (byteCount != null && byteCount >= 0) Text(
                    if (byteCount < 1024) "$byteCount B" else if (byteCount < 1024*1024)
                        String.format(Locale.ROOT,"%.1f KB", byteCount/1024.0)
                    else String.format(Locale.ROOT,"%.1f MB",byteCount/(1024.0*1024)),
                    color=theme.onSurfaceVariant,style=MaterialTheme.typography.labelSmall)
                if (progress != null && progress.isFinite() && progress in 0f..1f)
                    LinearProgressIndicator(progress={progress}, modifier=Modifier.width(120.dp))
            }
            timestamp?.let { Text(it,style=MaterialTheme.typography.labelSmall,color=theme.onSurfaceVariant) }
        }
    }
}

@Composable
internal fun NativeRoundVideoCard(
    durationMs: Long, playing: Boolean, muted: Boolean,
    video: (@Composable () -> Unit)?, onPlayPause: (() -> Unit)?, onMute: (() -> Unit)?
) {
    Box(Modifier.size(204.dp).clip(CircleShape).background(Color.Black),contentAlignment=Alignment.Center) {
        video?.invoke()
        if (!playing) FilledTonalButton(onClick={ onPlayPause?.invoke() },enabled=video!=null&&onPlayPause!=null) { Text("▶") }
        Row(Modifier.align(Alignment.BottomCenter).padding(10.dp).background(Color.Black.copy(alpha=0.72f),CircleShape)
            .padding(horizontal=6.dp),verticalAlignment=Alignment.CenterVertically) {
            Text(displayedTime(durationMs),color=Color.White)
            TextButton(onClick={ onMute?.invoke() },enabled=video!=null&&onMute!=null) { Text(if(muted) "🔇" else "♪",color=Color.White) }
        }
        if (playing) TextButton(onClick={ onPlayPause?.invoke() },enabled=onPlayPause!=null,
            modifier=Modifier.align(Alignment.TopCenter).padding(top=6.dp)) { Text("Ⅱ", color=Color.White) }
    }
}
