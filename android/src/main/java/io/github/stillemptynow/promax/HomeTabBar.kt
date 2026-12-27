package io.github.stillemptynow.promax

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
internal fun HomeTabBar(current:Int,order:List<Int>,onSelect:(Int)->Unit) {
    val shell=Color(0xff1a1a1b)
    Box(Modifier.fillMaxWidth().padding(horizontal=4.dp),contentAlignment=Alignment.Center) {
        Row(Modifier.widthIn(max=510.dp).fillMaxWidth()
            .clip(CircleShape).background(shell).border(1.dp,Color(0xff303033),CircleShape)
            .selectableGroup().padding(4.dp)) {
            order.forEach { id -> key(id) {
                val active=id==current
                val ink=if (active) MaterialTheme.colorScheme.primary else Color(0xffededf0)
                Column(Modifier.weight(1f).clip(CircleShape)
                    .background(if (active) Color(0xff37373a) else Color.Transparent)
                    .selectable(selected=active,role=Role.Tab,onClick={ onSelect(id) })
                    .heightIn(min=48.dp).padding(vertical=3.dp,horizontal=2.dp),
                    horizontalAlignment=Alignment.CenterHorizontally,verticalArrangement=Arrangement.Center) {
                    if (id == 0) ConversationSymbol(ink,shell)
                    else Icon(when (id) {
                        1 -> Icons.Default.Person
                        2 -> Icons.Default.Call
                        else -> Icons.Default.Settings
                    },null,tint=ink,modifier=Modifier.size(22.dp))
                    Text(NativeHomeTabs.labels[id],fontSize=11.sp,lineHeight=14.sp,color=ink,
                        textAlign=TextAlign.Center,fontWeight=if (active) FontWeight.SemiBold else FontWeight.Medium,
                        maxLines=2,overflow=TextOverflow.Ellipsis)
                }
            } }
        }
    }
}

// Two overlapping speech bubbles, not a mail envelope. The tab's text supplies its accessible name.
@Composable
private fun ConversationSymbol(ink:Color,outline:Color) {
    Canvas(Modifier.size(23.dp)) {
        val u=size.minDimension/24f
        fun bubble(x:Float,y:Float,w:Float,h:Float,edge:Boolean) {
            val rect=Offset(x*u,y*u)
            val bounds=Size(w*u,h*u)
            val round=CornerRadius(3.2f*u,3.2f*u)
            val tail=Path().apply {
                moveTo((x+w-6)*u,(y+h-1)*u); lineTo((x+w-2)*u,(y+h+2)*u)
                lineTo((x+w-2)*u,(y+h-2)*u); close()
            }
            if (edge) {
                drawPath(tail,outline,style=Stroke(2.5f*u))
                drawRoundRect(outline,rect,bounds,round,style=Stroke(2.5f*u))
            }
            drawRoundRect(ink,rect,bounds,round)
            drawPath(tail,ink)
        }
        bubble(1f,3f,15f,12f,false)
        bubble(8f,8f,15f,12f,true)
    }
}
