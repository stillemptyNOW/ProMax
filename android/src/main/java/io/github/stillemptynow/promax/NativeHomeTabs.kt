package io.github.stillemptynow.promax

import java.util.Locale

/** Navigation identity does not depend on visual position or localized labels. */
internal object NativeHomeTabs {
    val labels = listOf("Чаты","Контакты","Звонки","Настройки")
    private val keys = listOf("chats","contacts","calls","settings")
    val defaults = keys.indices.toList()

    fun restore(value:String?):List<Int> {
        val parsed = value?.split(',')?.map { keys.indexOf(it) } ?: return defaults
        return if (valid(parsed)) parsed else defaults
    }
    fun encode(order:List<Int>):String = (if (valid(order)) order else defaults).joinToString(",") { keys[it] }
    fun move(order:List<Int>,index:Int,direction:Int):List<Int> {
        if (!valid(order)) return defaults
        if (direction != -1 && direction != 1 || index !in order.indices || index+direction !in order.indices) return order
        return order.toMutableList().apply { add(index+direction,removeAt(index)) }
    }
    private fun valid(order:List<Int>) = order.size == keys.size && order.toSet() == defaults.toSet()
}

internal fun settingsInitials(name:String):String =
    name.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }.take(2)
        .joinToString("") { String(Character.toChars(it.codePointAt(0))).uppercase(Locale.ROOT) }

internal fun nativeSettingsSearchMatches(query:String, text:String):Boolean =
    query.trim().split(Regex("\\s+")).filter { it.isNotBlank() }
        .all { text.contains(it,ignoreCase=true) }
