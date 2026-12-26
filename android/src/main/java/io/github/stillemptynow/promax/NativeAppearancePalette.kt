package io.github.stillemptynow.promax

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.TextFieldColors
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color

internal val LocalProMaxAppearance = staticCompositionLocalOf { NativeAppearance.dark }

internal object ProMaxPalette {
    val accent = Color(0xffb0afff)
    val darkPanel = Color(0xff1d1d21)
    val darkIncoming = Color(0xff202024)
    val outgoing = Color(0xff3d3f67)
    val black = Color(0xff000000)
    val oledElevated = Color(0xff101010)
    val oledIncoming = Color(0xff1c1c1c)
    val oledOutline = Color(0xff707078)
    val oledMessageOutline = Color(0xffa4a4ab)
    val oledQuote = Color(0xff101014)
    val oledMetadata = Color(0xffa8a8af)
    val selectedDark = Color(0xff363641)
    val selectedOLED = Color(0xff202024)

    fun panel(appearance: NativeAppearance) = if (appearance == NativeAppearance.oled) black else darkPanel
    fun toolbar(appearance: NativeAppearance) = if (appearance == NativeAppearance.oled) black else darkIncoming
    fun incoming(appearance: NativeAppearance) = if (appearance == NativeAppearance.oled) oledIncoming else darkIncoming
    fun selected(appearance: NativeAppearance) = if (appearance == NativeAppearance.oled) selectedOLED else selectedDark
}

@Composable
internal fun ProMaxTheme(appearance: NativeAppearance, content: @Composable () -> Unit) {
    val actual = if (appearance == NativeAppearance.oled) NativeAppearance.oled else NativeAppearance.dark
    val scheme = if (actual == NativeAppearance.oled) {
        darkColorScheme(
            primary=ProMaxPalette.accent,
            background=ProMaxPalette.black,
            surface=ProMaxPalette.black,
            surfaceDim=ProMaxPalette.black,
            surfaceBright=Color(0xff242424),
            surfaceContainerLowest=ProMaxPalette.black,
            surfaceContainerLow=Color(0xff080808),
            surfaceContainer=ProMaxPalette.oledElevated,
            surfaceContainerHigh=Color(0xff161616),
            surfaceContainerHighest=ProMaxPalette.oledIncoming,
            onBackground=Color.White,
            onSurface=Color.White,
            onSurfaceVariant=Color(0xffc7c7ce),
            surfaceTint=ProMaxPalette.black,
            outline=ProMaxPalette.oledOutline,
            outlineVariant=Color(0xff2e2e2e)
        )
    } else darkColorScheme(primary=ProMaxPalette.accent,background=Color.Black,surface=ProMaxPalette.darkPanel)
    CompositionLocalProvider(LocalProMaxAppearance provides actual) {
        MaterialTheme(colorScheme=scheme,content=content)
    }
}

@Composable
internal fun proMaxComposerColors(): TextFieldColors =
    if (LocalProMaxAppearance.current == NativeAppearance.oled) {
        TextFieldDefaults.colors(
            focusedContainerColor=ProMaxPalette.black,
            unfocusedContainerColor=ProMaxPalette.black,
            disabledContainerColor=ProMaxPalette.black,
            errorContainerColor=ProMaxPalette.black,
            unfocusedIndicatorColor=ProMaxPalette.oledOutline
        )
    } else TextFieldDefaults.colors()

internal fun NativeAppearance.androidTitle(): String = when(this) {
    NativeAppearance.oled -> "OLED Black (#000000)"
    NativeAppearance.dark -> "Тёмное"
    NativeAppearance.light -> "Светлое"
    NativeAppearance.system -> "Системное"
}
