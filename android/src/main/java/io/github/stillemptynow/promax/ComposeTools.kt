package io.github.stillemptynow.promax

import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.*
import androidx.compose.ui.text.style.TextDecoration
import org.json.JSONArray
import org.json.JSONObject

internal enum class Mark(val marker:String,val title:String) {
    STRONG("**","Жирный"), EMPHASIZED("__","Курсив"), UNDERLINE("++","Подчёркнутый"),
    STRIKETHROUGH("~~","Зачёркнутый"), MONOSPACED("\u0060","Моноширинный")
}

internal data class MessageFormat(val text:String,val spans:JSONArray) {
    companion object {
        fun parse(source:String,enabled:Boolean):MessageFormat {
            val spans = JSONArray()
            if (!enabled) return MessageFormat(source,spans)
            val text = StringBuilder()
            var index = 0
            while (index < source.length) {
                val mark = Mark.entries.firstOrNull { source.startsWith(it.marker,index) }
                if (mark != null) {
                    val start = index + mark.marker.length
                    val end = source.indexOf(mark.marker,start)
                    if (end > start) {
                        spans.put(JSONObject().put("type",mark.name).put("from",text.length).put("length",end-start))
                        text.append(source,start,end)
                        index = end + mark.marker.length
                        continue
                    }
                }
                text.append(source[index++])
            }
            return MessageFormat(text.toString(),spans)
        }
    }

    fun render() = buildAnnotatedString {
        append(text)
        repeat(minOf(512,spans.length())) {
            val item = spans.optJSONObject(it) ?: return@repeat
            val start = item.optInt("from",-1)
            val count = item.optInt("length")
            if (start !in text.indices || count !in 1..(text.length-start)) return@repeat
            val style = when(item.optString("type")) {
                "STRONG" -> SpanStyle(fontWeight=FontWeight.Bold)
                "EMPHASIZED" -> SpanStyle(fontStyle=FontStyle.Italic)
                "UNDERLINE" -> SpanStyle(textDecoration=TextDecoration.Underline)
                "STRIKETHROUGH" -> SpanStyle(textDecoration=TextDecoration.LineThrough)
                "MONOSPACED" -> SpanStyle(fontFamily=FontFamily.Monospace)
                else -> return@repeat
            }
            addStyle(style,start,start+count)
        }
    }
}
