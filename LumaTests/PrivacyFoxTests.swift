import UIKit
import XCTest
@testable import ProMax

final class PrivacyFoxTests: XCTestCase {
    @MainActor func testCoverIsOpaqueAndUsesBundledFox() async {
        let cover = PrivacySnapshotCoverView(frame:CGRect(x:0,y:0,width:375,height:812))
        cover.layoutIfNeeded()
        XCTAssertTrue(cover.isOpaque)
        XCTAssertEqual(cover.backgroundColor,.black)
        XCTAssertTrue(cover.accessibilityViewIsModal)
        XCTAssertEqual(cover.accessibilityLabel,"Содержимое ProMax скрыто")
        let stack = cover.subviews.compactMap { $0 as? UIStackView }.first
        let image = stack?.arrangedSubviews.first as? UIImageView
        XCTAssertNotNil(image?.image)
        XCTAssertEqual(image?.bounds.size,CGSize(width:116,height:116))
    }
}
