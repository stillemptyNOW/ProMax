package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test

class NativeSettingsSearchTest {
    @Test fun wordsMustAllMatchRealSetting() {
        assertTrue(nativeSettingsSearchMatches("  OLED оформление  ","Оформление Тема OLED Black"))
        assertTrue(nativeSettingsSearchMatches("  ","Уведомления"))
        assertFalse(nativeSettingsSearchMatches("OLED устройства","Оформление Тема OLED Black"))
        assertTrue(nativeSettingsSearchMatches("ПЕРВОЕ звонки","Подтверждения Первое сообщение звонки"))
    }
}
