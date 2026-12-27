import XCTest
@testable import ProMax

final class NativeTabLayoutTests: XCTestCase {
    func testEveryVisibleOrderAndSelection() {
        var visited = Set<String>()
        func visit(_ layout: TabBarLayout) {
            guard visited.insert(layout.encoded).inserted else { return }
            XCTAssertEqual(TabBarLayout(restoring:layout.encoded),layout)
            XCTAssertTrue(layout.order.contains(.chats) && layout.order.contains(.settings))
            XCTAssertEqual(Set(layout.order).count,layout.order.count)
            for tab in PrimaryTab.allCases {
                XCTAssertEqual(layout.resolvedSelection(tab),layout.order.contains(tab) ? tab : .chats)
                var toggled = layout
                toggled.setVisible(tab,!layout.order.contains(tab))
                XCTAssertEqual(toggled.order.contains(tab),tab.essential || !layout.order.contains(tab))
                visit(toggled)
                guard let index = layout.order.firstIndex(of:tab) else { continue }
                for direction in [-1,1] {
                    var moved = layout
                    let next = index + direction
                    moved.move(tab,to:next)
                    var expected = layout.order
                    if expected.indices.contains(next) { expected.swapAt(index,next) }
                    XCTAssertEqual(moved.order,expected)
                    XCTAssertEqual(moved.resolvedSelection(tab),tab)
                    visit(moved)
                }
            }
        }
        visit(TabBarLayout())
        XCTAssertEqual(visited.count,38)
    }
}
