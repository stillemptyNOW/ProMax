package io.github.stillemptynow.promax

import androidx.compose.foundation.background
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

// Compact reading-first chrome. Avatar colors distinguish identities visually;
// they do not represent presence, permissions or any other server state.
private val avatarTones = listOf(
    Color(0xff354956), Color(0xff4b405e), Color(0xff364b40),
    Color(0xff56473b), Color(0xff3c465f), Color(0xff52404e)
)

@Composable
internal fun ProMaxAvatar(seed: Long, title: String, size: Dp = 44.dp) {
    val initials = remember(title) {
        title.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }.take(2)
            .joinToString("") { String(Character.toChars(it.codePointAt(0))).uppercase(Locale.getDefault()) }
            .ifBlank { "?" }
    }
    val tone = avatarTones[java.lang.Math.floorMod(seed, avatarTones.size.toLong()).toInt()]
    Box(Modifier.size(size).background(tone,CircleShape).clearAndSetSemantics { },contentAlignment=Alignment.Center) {
        Text(initials,color=Color(0xfff2f2f5),fontWeight=FontWeight.Medium,
            fontSize=when { size >= 96.dp -> 34.sp; size >= 64.dp -> 24.sp; size < 40.dp -> 12.sp; else -> 16.sp },maxLines=1,overflow=TextOverflow.Clip)
    }
}

@Composable
internal fun ProMaxPageTitle(title:String, modifier:Modifier=Modifier) {
    Text(title,modifier,fontSize=27.sp,fontWeight=FontWeight.Bold,maxLines=1,overflow=TextOverflow.Ellipsis)
}

@Composable
internal fun ProMaxCompactSearch(value:String,onChange:(String)->Unit,hint:String,modifier:Modifier=Modifier) {
    val scheme = MaterialTheme.colorScheme
    val style = MaterialTheme.typography.bodyMedium.copy(color=scheme.onSurface)
    BasicTextField(value,onChange,modifier.heightIn(min=48.dp),singleLine=true,
        textStyle=style,cursorBrush=SolidColor(scheme.primary),decorationBox={ field ->
            Row(Modifier.fillMaxWidth().heightIn(min=48.dp)
                .background(scheme.surfaceContainerHigh,RoundedCornerShape(24.dp))
                .padding(horizontal=14.dp,vertical=10.dp),
                horizontalArrangement=Arrangement.spacedBy(9.dp),verticalAlignment=Alignment.CenterVertically) {
                Icon(Icons.Default.Search,null,modifier=Modifier.size(19.dp),tint=scheme.onSurfaceVariant)
                Box(Modifier.weight(1f)) {
                    if (value.isEmpty()) Text(hint,color=scheme.onSurfaceVariant,style=style,maxLines=1,overflow=TextOverflow.Ellipsis)
                    field()
                }
            }
        })
}

internal fun proMaxRoomTime(timestamp:Long,now:Long=System.currentTimeMillis()):String? {
    if (timestamp <= 0 || timestamp > 253_402_300_799_999L) return null
    val current = Calendar.getInstance().apply { timeInMillis=now }
    val date = Calendar.getInstance().apply { timeInMillis=timestamp }
    val sameYear = date.get(Calendar.YEAR) == current.get(Calendar.YEAR)
    val today = sameYear && date.get(Calendar.DAY_OF_YEAR) == current.get(Calendar.DAY_OF_YEAR)
    val pattern = if (today) "HH:mm" else if (sameYear) "dd.MM" else "dd.MM.yy"
    return SimpleDateFormat(pattern,Locale.getDefault()).format(Date(timestamp))
}

@Composable
internal fun ProMaxState(
    title:String,
    message:String,
    modifier:Modifier=Modifier,
    loading:Boolean=false,
    action:String?=null,
    onAction:()->Unit={}
) {
    Box(modifier.fillMaxWidth(),contentAlignment=Alignment.Center) {
        Column(Modifier.widthIn(max=340.dp).padding(horizontal=20.dp,vertical=22.dp),
            horizontalAlignment=Alignment.CenterHorizontally,verticalArrangement=Arrangement.spacedBy(6.dp)) {
            if (loading) CircularProgressIndicator(Modifier.size(24.dp),color=MaterialTheme.colorScheme.onSurfaceVariant,strokeWidth=2.dp)
            Text(title,Modifier.semantics { heading() },fontSize=19.sp,lineHeight=24.sp,
                fontWeight=FontWeight.SemiBold,textAlign=TextAlign.Center)
            Text(message,fontSize=14.sp,lineHeight=19.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,textAlign=TextAlign.Center)
            if (action != null && !loading) TextButton(onClick=onAction,modifier=Modifier.heightIn(min=48.dp)) { Text(action) }
        }
    }
}

@Composable
internal fun ProMaxSectionTitle(label:String) {
    Text(label,Modifier.fillMaxWidth().padding(top=12.dp,bottom=4.dp),
        style=MaterialTheme.typography.titleSmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
internal fun ProMaxSettingToggle(label:String,checked:Boolean,enabled:Boolean,onChange:(Boolean)->Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min=56.dp)
        .toggleable(value=checked,enabled=enabled,role=Role.Switch,onValueChange=onChange)
        .padding(horizontal=4.dp,vertical=4.dp),
        verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(12.dp)) {
        Text(label,Modifier.weight(1f),style=MaterialTheme.typography.bodyLarge)
        Switch(checked=checked,onCheckedChange=null,enabled=enabled)
    }
}

@Composable
internal fun ProMaxDivider(modifier:Modifier=Modifier) {
    HorizontalDivider(modifier=modifier,color=if (LocalProMaxAppearance.current == NativeAppearance.oled)
        Color(0xff27272c) else Color(0xff303036))
}
