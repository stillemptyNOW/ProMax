import XCTest
@testable import ProMax

final class NativeSettingsSearchTests: XCTestCase {
    func testRealSettingMatchesAllWords() {
        XCTAssertTrue(NativeSettingsSearch.matches("  OLED оформление  ",in:"Оформление Тема OLED Black"))
        XCTAssertTrue(NativeSettingsSearch.matches("  ",in:"Уведомления"))
        XCTAssertFalse(NativeSettingsSearch.matches("OLED устройства",in:"Оформление Тема OLED Black"))
        XCTAssertTrue(NativeSettingsSearch.matches("ПЕРВОЕ звонки",in:"Подтверждения Первое сообщение звонки"))
    }
}
