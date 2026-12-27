package io.github.stillemptynow.promax

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
internal fun ColumnScope.ChatListHeader(syncEnabled:Boolean,onSync:()->Unit,menu:@Composable ()->Unit) {
    val colors=MaterialTheme.colorScheme
    Column(Modifier.widthIn(max=720.dp).fillMaxWidth().align(Alignment.CenterHorizontally),horizontalAlignment=Alignment.CenterHorizontally) {
        // App-owned content inside the host's real safeDrawingPadding, not system chrome.
        val stroke=with(LocalDensity.current) { 1f.toDp() }
        Row(Modifier.widthIn(min=108.dp).heightIn(min=26.dp).clip(CircleShape)
            .background(Color.Black).border(stroke,Color.White.copy(alpha=.26f),CircleShape)
            .padding(horizontal=11.dp,vertical=2.dp).clearAndSetSemantics { contentDescription="ProMax" },
            verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(5.dp,Alignment.CenterHorizontally)) {
            Image(painterResource(R.drawable.fox),null,Modifier.size(20.dp))
            Text("PROMAX",fontSize=13.sp,lineHeight=16.sp,fontFamily=FontFamily.SansSerif,
                fontWeight=FontWeight.Bold,color=Color.White)
        }
        Row(Modifier.fillMaxWidth().padding(top=6.dp),verticalAlignment=Alignment.CenterVertically) {
            Box(Modifier.weight(1f),contentAlignment=Alignment.CenterStart) {
                ChatListChromeButton("Синхронизация",Icons.Default.Refresh,syncEnabled,onSync)
            }
            Text("Чаты",Modifier.clip(CircleShape).background(colors.surfaceContainerHigh)
                .padding(horizontal=15.dp,vertical=7.dp).semantics { heading() },
                fontWeight=FontWeight.SemiBold,fontSize=16.sp,lineHeight=20.sp)
            Box(Modifier.weight(1f),contentAlignment=Alignment.CenterEnd) { Box { menu() } }
        }
    }
}

@Composable
internal fun ChatListChromeButton(label:String,icon:ImageVector,enabled:Boolean=true,onClick:()->Unit) {
    IconButton(onClick=onClick,enabled=enabled,modifier=Modifier.size(48.dp)) {
        Box(Modifier.size(42.dp).background(MaterialTheme.colorScheme.surfaceContainerHigh,CircleShape),
            contentAlignment=Alignment.Center) { Icon(icon,label,Modifier.size(22.dp)) }
    }
}

// Use neutral initials only as fallback. They say nothing about story, presence or mutual contact.
@Composable
internal fun ListMonogram(title:String,size:Dp) {
    val letter=remember(title) { ListProfilePresentation.initials(title) }
    Box(Modifier.size(size).background(MaterialTheme.colorScheme.surfaceContainerHighest,CircleShape)
        .clearAndSetSemantics { },contentAlignment=Alignment.Center) {
        if (letter.isEmpty()) Icon(Icons.Default.Person,null,Modifier.size(size * .40f))
        else Text(letter,fontWeight=FontWeight.SemiBold,fontSize=if (size>=72.dp) 30.sp else 17.sp,
            maxLines=1,overflow=TextOverflow.Clip)
    }
}

@Composable
internal fun DeviceListDestination(title:String,subtitle:String,icon:Int,enabled:Boolean,onClick:()->Unit) {
    val colors=MaterialTheme.colorScheme
    Row(Modifier.fillMaxWidth().heightIn(min=56.dp).clickable(enabled=enabled,role=Role.Button,onClick=onClick)
        .semantics(mergeDescendants=true) { }
        .padding(vertical=4.dp),verticalAlignment=Alignment.CenterVertically,
        horizontalArrangement=Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(44.dp).background(colors.surfaceContainerHigh,CircleShape),contentAlignment=Alignment.Center) {
            Icon(painterResource(icon),null,Modifier.size(19.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(title,fontWeight=FontWeight.SemiBold,fontSize=15.sp)
            Text(subtitle,color=colors.onSurfaceVariant,fontSize=12.sp,lineHeight=16.sp)
        }
        Icon(Icons.Default.KeyboardArrowRight,null,Modifier.size(18.dp),tint=colors.onSurfaceVariant)
    }
    ProMaxDivider(Modifier.padding(start=56.dp))
}

@Composable
internal fun ListFilter(label:String,selected:Boolean,onClick:()->Unit) {
    val colors=MaterialTheme.colorScheme
    Box(Modifier.heightIn(min=48.dp).widthIn(min=48.dp,max=220.dp)
        .selectable(selected,role=Role.Tab,onClick=onClick),contentAlignment=Alignment.Center) {
        Text(label,Modifier.background(if (selected) colors.surfaceContainerHigh else Color.Transparent,CircleShape)
            .padding(horizontal=12.dp,vertical=6.dp),color=colors.onSurface,fontSize=14.sp,
            fontWeight=if (selected) FontWeight.SemiBold else FontWeight.Normal,
            maxLines=2,overflow=TextOverflow.Ellipsis)
    }
}

@Composable
internal fun ProfileChatAction(onClick:()->Unit) {
    Column(Modifier.widthIn(min=64.dp).clip(RoundedCornerShape(14.dp))
        .clickable(role=Role.Button,onClickLabel="Открыть чат",onClick=onClick).padding(horizontal=8.dp,vertical=4.dp),
        horizontalAlignment=Alignment.CenterHorizontally) {
        Box(Modifier.size(40.dp).background(MaterialTheme.colorScheme.surfaceContainerHigh,CircleShape),
            contentAlignment=Alignment.Center) { Icon(Icons.Default.Email,null,Modifier.size(20.dp)) }
        Text("Чат",fontSize=13.sp,lineHeight=17.sp)
    }
}

@Composable
internal fun ProfileValueRow(label:String,value:String,onClick:(()->Unit)?=null) {
    val colors=MaterialTheme.colorScheme
    val action=if (onClick==null) Modifier else Modifier.clickable(role=Role.Button,onClickLabel="Скопировать ID MAX",onClick=onClick)
    BoxWithConstraints(Modifier.fillMaxWidth().heightIn(min=48.dp).then(action)
        .semantics(mergeDescendants=true) { contentDescription="$label: $value" }
        .padding(horizontal=12.dp,vertical=8.dp)) {
        val ink=if (onClick!=null) colors.primary else colors.onSurface
        val availableWidth=maxWidth
        if (availableWidth < 265.dp || LocalDensity.current.fontScale>1.3f) {
            Column { Text(label,color=ink,fontSize=15.sp); Text(value,color=colors.onSurfaceVariant,fontSize=15.sp) }
        } else Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically,
            horizontalArrangement=Arrangement.spacedBy(8.dp)) {
            Text(label,Modifier.weight(1f),color=ink,fontSize=15.sp)
            Text(value,Modifier.widthIn(max=availableWidth*0.52f),color=if(onClick!=null) ink else colors.onSurfaceVariant,
                fontSize=15.sp,textAlign=TextAlign.End)
            if (onClick!=null) Icon(painterResource(R.drawable.list_copy),null,Modifier.size(17.dp),tint=ink)
        }
    }
}
