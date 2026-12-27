package io.github.stillemptynow.promax

import android.Manifest
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import java.io.File
import java.util.UUID

/** Local review only. No synthetic fixtures, send, file upload or transcription. */
internal class AndroidComposerRecordingModel(private val context: Context) {
    enum class Mode { VOICE, VIDEO }
    var mode by mutableStateOf(Mode.VOICE); private set
    var phase by mutableStateOf(RecordingGesturePolicy.Phase.IDLE); private set
    val busy get() = phase != RecordingGesturePolicy.Phase.IDLE
    var hint by mutableStateOf<String?>(null); private set
    var elapsed by mutableLongStateOf(0L); private set
    var waveform by mutableStateOf<List<Float>>(emptyList()); private set
    var playing by mutableStateOf(false); private set
    var progress by mutableFloatStateOf(0f); private set
    private val policy = RecordingGesturePolicy()
    private var recorder: NativeVoiceNoteRecorder? = null
    private var player: MediaPlayer? = null
    private var prepared = false
    private var clip: File? = null
    private var permissionFor: UUID? = null
    private var permissionGuard: (() -> Boolean)? = null
    private var lockOnPermission = false
    private val main = Handler(Looper.getMainLooper())
    private val poll = object: Runnable {
        override fun run() {
            if (phase != RecordingGesturePolicy.Phase.REVIEW || player == null) return
            try {
                playing = player?.isPlaying == true
                val at = player?.currentPosition ?: 0
                if (elapsed > 0) progress=(at.toFloat()/elapsed.toFloat()).coerceIn(0f,1f)
                if (playing) main.postDelayed(this,150)
            } catch (_:Exception) { playing=false }
        }
    }

    private fun sync() { phase=policy.phase }
    fun toggleMode() {
        if (busy) return
        mode=if (mode==Mode.VOICE) Mode.VIDEO else Mode.VOICE
        hint=null
    }
    fun clearHint() { hint=null }
    private fun audioAvailable(): Boolean {
        val audio=context.getSystemService(AudioManager::class.java) ?: return false
        val activity=composerActivity(context) ?: return false
        return activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) && audio.mode == AudioManager.MODE_NORMAL && !audio.isMusicActive
    }
    fun begin(locked:Boolean,permissionRequest:()->Unit,admissible:()->Boolean) {
        if (busy) return
        if (!admissible() || !audioAvailable() || context.applicationContext is OfflineUiSnapshotSource) {
            hint="Запись сейчас недоступна.";return
        }
        if (mode == Mode.VIDEO) {
            hint="Запись кружков Android ещё не подключена.";return
        }
        if (policy.begin() != RecordingGesturePolicy.Action.REQUEST_PERMISSION) return
        sync(); hint=null; elapsed=0; waveform=emptyList(); progress=0f
        val id=checkNotNull(policy.epoch)
        permissionFor=id; permissionGuard=admissible; lockOnPermission=locked
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO)==PackageManager.PERMISSION_GRANTED)
            permissionResult(true)
        else {
            // New grant always requires a fresh hold. Permission activity
            // pauses the composer, and its result cannot start capture later.
            cancel()
            permissionFor=null; permissionGuard=null
            try { permissionRequest(); hint="Разрешите микрофон, затем удерживайте кнопку снова." }
            catch (_:Exception) { hint="Разрешение микрофона недоступно." }
        }
    }

    fun permissionResult(granted:Boolean) {
        val id=permissionFor ?: return
        val allowed=permissionGuard ?: return
        permissionFor=null; permissionGuard=null
        if (policy.epoch!=id || !allowed() || !audioAvailable()) { cancel();return }
        if (policy.permission(id,granted) != RecordingGesturePolicy.Action.START_CAPTURE) {
            sync(); hint="Нужно разрешение на микрофон.";return
        }
        if (lockOnPermission) policy.drag(0f,-80f)
        sync()
        val rec=NativeVoiceNoteRecorder(context)
        recorder=rec
        rec.start(onMeter={ time,bars ->
            if (policy.epoch==id && allowed()) { elapsed=time;waveform=bars }
        },onResult={ value ->
            rec.close()
            value.fold(onSuccess={ result ->
                if (policy.epoch!=id || !allowed()) {
                    discard(result.file)
                    if (policy.epoch==id) cancel()
                } else {
                    if (phase==RecordingGesturePolicy.Phase.HELD || phase==RecordingGesturePolicy.Phase.LOCKED) policy.finish()
                    policy.finished(id,true);sync()
                    if (phase==RecordingGesturePolicy.Phase.REVIEW) {
                        recorder=null;clip=result.file;elapsed=result.durationMs;waveform=result.waveform
                    } else { discard(result.file);cancel() }
                }
            },onFailure={
                if (policy.epoch==id) {
                    recorder=null;policy.cancel();sync();stopAndDiscard()
                    hint="Не удалось записать или запись слишком короткая."
                }
            })
        })
    }

    fun drag(x:Float,y:Float) {
        val action=policy.drag(x,y);sync()
        if (action==RecordingGesturePolicy.Action.CANCEL) stopAndDiscard()
    }
    fun release() {
        val action=policy.release();sync()
        when(action) {
            RecordingGesturePolicy.Action.CANCEL -> stopAndDiscard()
            RecordingGesturePolicy.Action.FINISH_FOR_REVIEW -> recorder?.stopForReview()
            else -> Unit
        }
    }
    fun finish() { if (policy.finish()==RecordingGesturePolicy.Action.FINISH_FOR_REVIEW) recorder?.stopForReview();sync() }
    fun cancel() { policy.cancel();sync();stopAndDiscard() }
    private fun stopAndDiscard() {
        permissionFor=null;permissionGuard=null
        recorder?.cancel();recorder?.close();recorder=null
        main.removeCallbacks(poll)
        try { player?.release() } catch (_:Exception) {}
        player=null;prepared=false
        clip?.let(::discard);clip=null
        elapsed=0;waveform=emptyList();progress=0f;playing=false
    }
    private fun discard(file:File) {
        val parent=file.absoluteFile.parentFile
        val expected=context.cacheDir.resolve("voice-review").absoluteFile
        val uuid=runCatching { UUID.fromString(file.nameWithoutExtension) }.isSuccess
        if (parent==expected && uuid) file.delete()
    }
    fun togglePlayback() {
        if (phase!=RecordingGesturePolicy.Phase.REVIEW) return
        val source=clip ?: return
        if (player!=null) {
            if (!prepared) return
            try {
                if (player!!.isPlaying) { player!!.pause();playing=false;main.removeCallbacks(poll) }
                else { if (progress>=0.99f) player!!.seekTo(0);player!!.start();main.post(poll) }
            } catch (_:Exception) { hint="Ошибка воспроизведения." }
            return
        }
        val p=MediaPlayer();player=p
        try {
            p.setDataSource(source.absolutePath)
            p.setOnPreparedListener {
                if (player===p && phase==RecordingGesturePolicy.Phase.REVIEW) {
                    prepared=true;p.start();main.post(poll)
                }
            }
            p.setOnCompletionListener { if (player===p) { playing=false;progress=1f } }
            p.setOnErrorListener { _,_,_ ->
                if (player===p) { p.release();player=null;prepared=false;playing=false;hint="Ошибка воспроизведения." }
                true
            }
            p.prepareAsync()
        } catch (_:Exception) { p.release();player=null;prepared=false;hint="Ошибка воспроизведения." }
    }
}

private fun composerActivity(start:Context):ComponentActivity? {
    var context=start
    while(context is ContextWrapper && context !is ComponentActivity) {
        val next=context.baseContext
        if(next===context) return null
        context=next
    }
    return context as? ComponentActivity
}

@Composable
internal fun ComposerRecordingLifecycle(model:AndroidComposerRecordingModel) {
    val context=LocalContext.current
    val activity=composerActivity(context)
    DisposableEffect(activity,model) {
        val observer=LifecycleEventObserver { _,event-> if (event==Lifecycle.Event.ON_PAUSE) model.cancel() }
        activity?.lifecycle?.addObserver(observer)
        onDispose { activity?.lifecycle?.removeObserver(observer);model.cancel() }
    }
}

@Composable
internal fun ComposerRecordingPanel(model:AndroidComposerRecordingModel) {
    model.hint?.let { message ->
        Row(verticalAlignment=Alignment.CenterVertically) {
            Text(message,Modifier.weight(1f),style=MaterialTheme.typography.labelSmall,
                color=MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(onClick={model.clearHint()}) { Text("Закрыть") }
        }
    }
    when(model.phase) {
        RecordingGesturePolicy.Phase.REQUESTING,RecordingGesturePolicy.Phase.FINISHING -> LinearProgressIndicator(Modifier.fillMaxWidth())
        RecordingGesturePolicy.Phase.HELD,RecordingGesturePolicy.Phase.LOCKED -> Column(horizontalAlignment=Alignment.CenterHorizontally) {
            NativeVoiceMessageCard(model.elapsed,model.waveform,0f,false,null,null)
            Text(if(model.phase==RecordingGesturePolicy.Phase.LOCKED) "Запись закреплена" else "Влево — отменить · вверх — закрепить",
                style=MaterialTheme.typography.labelSmall)
            Row { TextButton(onClick=model::cancel) { Text("Отмена") }; TextButton(onClick=model::finish) { Text("Стоп") } }
        }
        RecordingGesturePolicy.Phase.REVIEW -> Column(horizontalAlignment=Alignment.CenterHorizontally) {
            NativeVoiceMessageCard(model.elapsed,model.waveform,model.progress,model.playing,model::togglePlayback,null)
            Text("Локальный предпросмотр. Отправка медиа пока недоступна.",style=MaterialTheme.typography.labelSmall)
            TextButton(onClick=model::cancel) { Text("Удалить запись",color=MaterialTheme.colorScheme.error) }
        }
        else -> Unit
    }
}

/** Real tap/hold/drag/release; native touch thresholds are in dp, not pixels. */
@Composable
internal fun NativeComposerRecordButton(
    model:AndroidComposerRecordingModel,enabled:Boolean,background:Color,outline:Color,begin:(Boolean)->Unit
) {
    val currentBegin by rememberUpdatedState(begin)
    val mode=model.mode
    val label=if(mode==AndroidComposerRecordingModel.Mode.VOICE) "Голосовое сообщение" else "Видеосообщение"
    Box(Modifier.size(48.dp).clip(CircleShape).background(background).border(1.dp,outline,CircleShape)
        .semantics {
            role=Role.Button;contentDescription=label
            if(!enabled) disabled()
            onClick(label="Сменить режим") { if(enabled) model.toggleMode();enabled }
            customActions=listOf(CustomAccessibilityAction("Начать запись") { if(enabled) currentBegin(true);enabled })
        }
        .pointerInput(model,enabled) {
            if (!enabled) return@pointerInput
            awaitEachGesture {
                var held=false
                try {
                    val down=awaitFirstDown(requireUnconsumed=false)
                    down.consume()
                    // A long timeout is distinguished from a normal release.
                    val tapped=withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
                        var moved=false
                        while(true) {
                            val event=awaitPointerEvent()
                            val ch=event.changes.firstOrNull { it.id==down.id } ?: return@withTimeoutOrNull false
                            if ((ch.position-down.position).getDistance()>viewConfiguration.touchSlop) moved=true
                            if(!ch.pressed) { ch.consume();return@withTimeoutOrNull !moved }
                            if(moved) return@withTimeoutOrNull false
                        }
                        @Suppress("UNREACHABLE_CODE")
                        false
                    }
                    if (tapped==true) model.toggleMode()
                    else if (tapped==null) {
                        held=true;currentBegin(false)
                        var dragDelta=Offset.Zero
                        while(true) {
                            val event=awaitPointerEvent()
                            val ch=event.changes.firstOrNull{it.id==down.id} ?: break
                            dragDelta += ch.positionChange()
                            if(!ch.pressed) { ch.consume();model.release();held=false;break }
                            model.drag(dragDelta.x/density,dragDelta.y/density);ch.consume()
                        }
                    }
                } finally { if(held) model.cancel() }
            }
        },contentAlignment=Alignment.Center) {
        NativeComposerGlyph(if(mode==AndroidComposerRecordingModel.Mode.VOICE) ComposerGlyph.MIC else ComposerGlyph.VIDEO,null)
    }
}

internal enum class ComposerGlyph { PAPERCLIP, EMOJI, MIC, VIDEO, SEND }

/** Small, locally drawn geometric symbols; no extended icon dependency. */
@Composable
internal fun NativeComposerGlyph(glyph:ComposerGlyph,label:String?) {
    val tint=when {
        glyph==ComposerGlyph.SEND -> Color.Black
        LocalProMaxAppearance.current!=NativeAppearance.oled -> MaterialTheme.colorScheme.onSurfaceVariant
        glyph==ComposerGlyph.EMOJI -> Color(0xffb8b8b8)
        else -> Color.White
    }
    Canvas(Modifier.size(22.dp).then(if(label==null) Modifier else Modifier.semantics { contentDescription=label })) {
        val w=size.width/24f
        val stroke=Stroke(width=1.8f*w,cap=StrokeCap.Round)
        fun p(x:Float,y:Float)=Offset(x*w,y*w)
        fun line(x1:Float,y1:Float,x2:Float,y2:Float)=drawLine(tint,p(x1,y1),p(x2,y2),strokeWidth=1.8f*w,cap=StrokeCap.Round)
        when(glyph) {
            ComposerGlyph.PAPERCLIP -> {
                val path=Path().apply {
                    moveTo(8f*w,14f*w);lineTo(15f*w,7f*w)
                    cubicTo(18f*w,4f*w,21f*w,8f*w,18f*w,11f*w)
                    lineTo(10f*w,19f*w);cubicTo(5f*w,24f*w,0f,18f*w,5f*w,13f*w)
                    lineTo(14f*w,4f*w)
                }
                drawPath(path,tint,style=stroke)
            }
            ComposerGlyph.EMOJI -> {
                val h=size.height
                val e=size.width
                val path=Path().apply {
                    moveTo(.5f*e,.07f*h)
                    cubicTo(.78f*e,.07f*h,.92f*e,.25f*h,.92f*e,.48f*h)
                    quadraticTo(.92f*e,.66f*h,.80f*e,.76f*h)
                    lineTo(.55f*e,.91f*h)
                    quadraticTo(.08f*e,.94f*h,.08f*e,.50f*h)
                    quadraticTo(.08f*e,.07f*h,.50f*e,.07f*h);close()
                    moveTo(.55f*e,.91f*h);quadraticTo(.49f*e,.65f*h,.80f*e,.76f*h)
                }
                drawPath(path,tint,style=stroke)
            }
            ComposerGlyph.SEND -> {
                line(12f,20f,12f,4f);line(12f,4f,5f,11f);line(12f,4f,19f,11f)
            }
            ComposerGlyph.MIC -> {
                drawRoundRect(tint,p(9f,2f),Size(6f*w,13f*w),androidx.compose.ui.geometry.CornerRadius(3f*w),style=stroke)
                drawArc(tint,0f,180f,false,p(6f,6f),Size(12f*w,13f*w),style=stroke)
                line(12f,19f,12f,22f);line(9f,22f,15f,22f)
            }
            ComposerGlyph.VIDEO -> {
                drawRoundRect(tint,p(2f,6f),Size(14f*w,12f*w),androidx.compose.ui.geometry.CornerRadius(2f*w),style=stroke)
                val lens=Path().apply { moveTo(16f*w,10f*w);lineTo(22f*w,6f*w);lineTo(22f*w,18f*w);lineTo(16f*w,14f*w) }
                drawPath(lens,tint,style=stroke)
            }
        }
    }
}
