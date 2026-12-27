package io.github.stillemptynow.promax

import java.text.BreakIterator
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

internal object ListProfilePresentation {
    // Match iOS ContactDisplayInitials: start at a letter, not at an emoji,
    // a bracket in a suffix or a numeric MAX ID. Keep Unicode graphemes intact.
    fun initials(name:String):String {
        val locale=Locale.ROOT
        val graphemes=BreakIterator.getCharacterInstance(locale)
        val parts=name.split(Regex("[\\p{Z}\\s]+")).asSequence().filter {
            it.isNotEmpty() && Character.isLetter(it.codePointAt(0))
        }.take(2).map {
            graphemes.setText(it)
            it.substring(0,graphemes.next())
        }.joinToString("").uppercase(locale)
        graphemes.setText(parts)
        val limit=graphemes.next(2)
        return if (limit==BreakIterator.DONE) parts else parts.substring(0,limit)
    }

    // A numeric search input / route alone is not proof of account ownership.
    fun mayShowId(peer:Long,owner:Long,exactContactId:Long?,namedByAccount:Boolean):Boolean =
        peer>0 && owner>0 && (exactContactId==peer || peer==owner || namedByAccount)

    fun registrationDate(millis:Long,zone:TimeZone=TimeZone.getDefault()):String =
        SimpleDateFormat("dd.MM.yyyy",Locale.ROOT).apply { timeZone=zone }.format(Date(millis))
}
