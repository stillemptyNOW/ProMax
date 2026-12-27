import SwiftUI
import XCTest
@testable import ProMax

final class OutlineBubbleShapeTests: XCTestCase {
    // Read the commands of the actual Shape, not a second geometry formula.
    private func commands(_ shape:OutlineBubbleShape,_ bounds:CGRect) -> [[CGPoint]] {
        var result:[[CGPoint]] = []
        shape.path(in:bounds).forEach {
            switch $0 {
            case .move(let p),.line(let p): result.append([p])
            case .quadCurve(let p,let c): result.append([p,c])
            case .curve(let p,let a,let b): result.append([p,a,b])
            case .closeSubpath: result.append([])
            }
        }
        return result
    }

    func testEveryPointMirrorsIncludingTailAcrossOneLineReplyAndLargeText() {
        for size in [CGSize(width:67,height:27),CGSize(width:170,height:30),
                     CGSize(width:188,height:63),CGSize(width:310,height:195)] {
            let frame=CGRect(origin:CGPoint(x:19,y:7),size:size)
            for endsRun in [false,true] {
                let left=commands(.init(own:false,endsRun:endsRun),frame)
                let right=commands(.init(own:true,endsRun:endsRun),frame)
                XCTAssertGreaterThan(right.count,7)
                XCTAssertEqual(left.map(\.count),right.map(\.count))
                XCTAssertEqual(right.last?.count,0,"Fill and outline must share one closed path")
                for (a,b) in zip(left.flatMap{$0},right.flatMap{$0}) {
                    XCTAssertEqual(a.x+b.x,frame.midX*2,accuracy:0.0001)
                    XCTAssertEqual(a.y,b.y,accuracy:0.0001)
                    for p in [a,b] {
                        let safe=frame.insetBy(dx:OutlineBubbleShape.lineWidth/2,dy:OutlineBubbleShape.lineWidth/2)
                        XCTAssertTrue(safe.contains(p),"No vertex/control may clip the stroke")
                    }
                }
            }
        }
    }

    func testTailDependsOnlyOnEndOfRunNeverMessageHeight() throws {
        for height:CGFloat in [24,27,29.9,30,30.1,44,90,220] {
            let frame=CGRect(x:7,y:21,width:180,height:height)
            for own in [false,true] {
                // Top/middle have a successor; standalone/bottom do not.
                let middle=commands(.init(own:own,endsRun:false),frame)
                let end=commands(.init(own:own,endsRun:true),frame)
                // No changes to the first, second or opposite-side corners.
                XCTAssertEqual(Array(middle.prefix(4)),Array(end.prefix(4)))
                XCTAssertEqual(Array(middle.suffix(5)),Array(end.suffix(5)))
                func extent(_ cmds:[[CGPoint]]) throws -> CGFloat {
                    let points=cmds.flatMap{$0}.map(\.x)
                    return try XCTUnwrap(own ? points.max() : points.min())
                }
                let gutter=try abs(extent(end)-extent(middle))
                XCTAssertEqual(gutter,OutlineBubbleShape.gutter,accuracy:0.0001,
                               "Even a 27pt single-line terminal row must have a tail")
            }
        }
    }
}
