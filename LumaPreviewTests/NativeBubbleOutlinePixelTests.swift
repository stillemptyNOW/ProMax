import XCTest
import UIKit

final class NativeBubbleOutlinePixelTests: XCTestCase {
    // All coordinates are from the actual laid-out message elements; the
    // normal fixture chat has a black background and two adjacent outgoing
    // one-line messages (114 & 115) at the bottom of its history.
    @MainActor func testTerminalTailIsVisibleBeyondPrecedingOneLineBubble() throws {
        continueAfterFailure = false
        let app=XCUIApplication()
        app.launchArguments=["--promax-preview","chats","--promax-preview-theme","oled",
                             "-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        func element(_ id:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        let chat=element("native-chat-row-41")
        XCTAssertTrue(chat.waitForExistence(timeout:20)); chat.tap()
        let first=element("message-114"), last=element("message-115")
        XCTAssertTrue(last.waitForExistence(timeout:20))
        XCTAssertTrue(first.waitForExistence(timeout:8))
        let input=element("composer-input")
        XCTAssertTrue(input.waitForExistence(timeout:8))
        let visible=XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            let screen=app.frame
            let firstFrame=first.frame
            guard screen.contains(firstFrame) else { return false }
            let lastFrame=last.frame
            guard screen.contains(lastFrame),
                  firstFrame.maxY <= lastFrame.minY+1 else { return false }
            let inputFrame=input.frame
            return lastFrame.maxY <= inputFrame.minY+1
        },object:nil)
        // Re-read each frame per poll, once; allow time for slow AX snapshots.
        XCTAssertEqual(XCTWaiter.wait(for:[visible],timeout:15),.completed)
        let shot=XCUIScreen.main.screenshot()
        let attachment=XCTAttachment(screenshot:shot)
        attachment.name="OLED-actual-terminal-tail"; attachment.lifetime = .deleteOnSuccess; add(attachment)
        let image=try XCTUnwrap(shot.image.cgImage)
        func rightEdge(_ row:XCUIElement) throws -> CGFloat {
            let frame=row.frame, screen=app.frame
            let sx=CGFloat(image.width)/screen.width, sy=CGFloat(image.height)/screen.height
            // Do not sample the next bubble, surrounding controls, or text
            // left of this final edge strip. Leave the last raster row in.
            let strip=CGRect(x:frame.maxX-24,y:frame.minY+1,width:24,height:frame.height-1)
            let px=CGRect(x:(strip.minX-screen.minX)*sx,y:(strip.minY-screen.minY)*sy,
                          width:strip.width*sx,height:strip.height*sy).integral
            let crop=try XCTUnwrap(image.cropping(to:px))
            let w=crop.width,h=crop.height
            var data=[UInt8](repeating:0,count:w*h*4)
            let column:Int?=data.withUnsafeMutableBytes { (raw:UnsafeMutableRawBufferPointer) -> Int? in
                guard let ctx=CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,
                    bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return nil }
                ctx.draw(crop,in:CGRect(x:0,y:0,width:w,height:h))
                for x in stride(from:w-1,through:0,by:-1) {
                    var n=0
                    for y in 0..<h {
                        let j=(y*w+x)*4
                        if min(raw[j],min(raw[j+1],raw[j+2])) > 85 { n += 1 }
                    }
                    if n >= 2 { return x }
                }
                return nil
            }
            return (px.minX+CGFloat(try XCTUnwrap(column)))/sx+screen.minX
        }
        let delta=try rightEdge(last)-rightEdge(first)
        XCTAssertGreaterThan(delta,3,"Short terminal bubble has lost its tail (beta12: 0pt)")
        XCTAssertLessThan(delta,8,"Tail must fit its six-point safe gutter")
        XCTAssertTrue(last.descendants(matching:.staticText)
            .matching(NSPredicate(format:"label CONTAINS %@", "Отправлено, подтверждено MAX")).firstMatch.exists)
    }
}
