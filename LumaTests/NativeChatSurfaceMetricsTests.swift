import XCTest
@testable import ProMax

final class NativeChatSurfaceMetricsTests: XCTestCase {
    typealias Metrics = NativeChatSurfaceMetrics

    func testCompactWidthsScaleWithViewport() {
        let widths = [320.0, 390.0, 430.0].map {
            Metrics.bubbleMaximumWidth(viewport:CGFloat($0),regular:false,accessibility:false)
        }
        XCTAssertEqual(widths, [228,281,311])
        XCTAssertTrue(zip(widths,widths.dropFirst()).allSatisfy { $0.0 < $0.1 })
    }

    func testAccessibilityLargerButPreservesOppositeGutter() {
        for viewport in [CGFloat(320),390,430,768] {
            let normal = Metrics.bubbleMaximumWidth(viewport:viewport,regular:viewport > 600,accessibility:false)
            let large = Metrics.bubbleMaximumWidth(viewport:viewport,regular:viewport > 600,accessibility:true)
            XCTAssertGreaterThan(large, normal)
            XCTAssertLessThanOrEqual(large, viewport - 2 * Metrics.transcriptInset - 42)
        }
    }

    func testLargeDesktopLikeWidthDoesNotStretchBubbleColumn() {
        XCTAssertEqual(Metrics.bubbleMaximumWidth(viewport:1024,regular:true,accessibility:false),440)
        XCTAssertEqual(Metrics.bubbleMaximumWidth(viewport:1024,regular:true,accessibility:true),480)
        XCTAssertEqual(Metrics.bubbleMaximumWidth(viewport:1024,regular:false,accessibility:false),360)
    }

    func testFallbackAndInvalidSizesFinite() {
        for width: CGFloat? in [nil,0,-1,.infinity,.nan] {
            XCTAssertEqual(Metrics.bubbleMaximumWidth(viewport:width,regular:false,accessibility:false),288)
            XCTAssertEqual(Metrics.bubbleMaximumWidth(viewport:width,regular:true,accessibility:false),390)
        }
        XCTAssertEqual(Metrics.bubbleMaximumWidth(viewport:1,regular:false,accessibility:true),1)
    }

    func testViewportInsetsAreSymmetricInRTLAndRejectInvalidGeometry() {
        XCTAssertEqual(Metrics.viewportWidth(430,leading:20,trailing:10),400)
        XCTAssertEqual(Metrics.viewportWidth(430,leading:10,trailing:20),400)
        XCTAssertNil(Metrics.viewportWidth(430,leading:-1,trailing:0))
        XCTAssertNil(Metrics.viewportWidth(430,leading:220,trailing:210))
        XCTAssertNil(Metrics.viewportWidth(.nan,leading:0,trailing:0))
    }

    func testComposerMinimumRadiusAndOneBottomBaseline() {
        XCTAssertEqual(Metrics.composerControlDiameter,44)
        XCTAssertEqual(Metrics.composerMinimumHeight,46)
        XCTAssertEqual(Metrics.composerCornerRadius,Metrics.composerMinimumHeight / 2)
        XCTAssertEqual(Metrics.composerBaselineInset,1)
        // The text field grows upward; the icon baseline remains the same
        // distance from the bottom as in its minimum capsule.
        let iconCenterFromBottom = Metrics.composerBaselineInset + Metrics.composerControlDiameter / 2
        XCTAssertEqual(iconCenterFromBottom,Metrics.composerCornerRadius)
    }

    func testNormalLatinAndRussianKeepInlineMetadata() {
        XCTAssertFalse(Metrics.separateMetadata(text:"hello",rightToLeft:false,accessibility:false))
        XCTAssertFalse(Metrics.separateMetadata(text:"Привет! 123",rightToLeft:false,accessibility:false))
    }

    func testBidiAndLargeTextUseIndependentFooter() {
        for text in ["مرحبا", "שלום", "hello مرحبا", "abc\u{202E}"] {
            XCTAssertTrue(Metrics.separateMetadata(text:text,rightToLeft:false,accessibility:false))
        }
        XCTAssertTrue(Metrics.separateMetadata(text:"Привет",rightToLeft:true,accessibility:false))
        XCTAssertTrue(Metrics.separateMetadata(text:"Привет",rightToLeft:false,accessibility:true))
    }
}
