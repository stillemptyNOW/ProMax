import XCTest
@testable import ProMax

final class NativeCircleMaskSoftwareRasterizerTests:XCTestCase {
    private let side=480
    private let permission=CircleMaskPermission(camera:true,microphone:true,foreground:true,scopeCurrent:true)

    private func effect(jaw:Double,centerX:Double=0.5,roll:Double=0) throws -> CircleMaskEffect {
        var policy=NativeCircleMaskPolicy()
        let scope=try XCTUnwrap(CircleMaskScope(owner:1,generation:1,chat:2))
        let lease=try XCTUnwrap(policy.start(scope:scope,explicitOptIn:true,permission:permission))
        let format=try XCTUnwrap(CircleMaskFrameFormat(width:480,height:480,orientation:.up))
        let first=try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:100),lease:lease,
                                             nowNS:100,permission:permission))
        let observation=CircleMaskObservation(x:centerX-0.25,y:0.25,width:0.5,height:0.5,
                                              confidence:0.98,rollRadians:roll,jaw:jaw)
        XCTAssertTrue(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:observation,
                                              nowNS:101,permission:permission))
        let next=try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:40_000_000),lease:lease,
                                            nowNS:40_000_000,permission:permission))
        guard case .fox=next.plan.effect else { throw NativeCircleMaskSoftwareRasterizer.Failure.invalidPose }
        return next.plan.effect
    }

    private func assertOpaque(_ bytes:[UInt8],file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertEqual(bytes.count,side*side*4,file:file,line:line)
        XCTAssertTrue(stride(from:3,to:bytes.count,by:4).allSatisfy{bytes[$0]==255},file:file,line:line)
    }

    func testOpaqueCoverUsesExactOriginalNeutralColorOnEveryPixel() throws {
        let bytes=try NativeCircleMaskSoftwareRasterizer.render(.cover)
        assertOpaque(bytes)
        XCTAssertTrue(stride(from:0,to:bytes.count,by:4).allSatisfy {
            let i: Int = $0
            let b: UInt8 = bytes[i]
            let g: UInt8 = bytes[i + 1]
            let r: UInt8 = bytes[i + 2]
            let a: UInt8 = bytes[i + 3]
            return b == 28 && g == 23 && r == 22 && a == 255
        })
        XCTAssertEqual(try NativeCircleMaskSoftwareRasterizer.render(.cover),bytes)
    }

    func testOriginalFoxLayersAndMouthStatesAreActuallyDifferentAndOpaque() throws {
        let closed=try NativeCircleMaskSoftwareRasterizer.render(effect(jaw:0.1))
        let open=try NativeCircleMaskSoftwareRasterizer.render(effect(jaw:0.5))
        assertOpaque(closed); assertOpaque(open)
        XCTAssertNotEqual(closed,open)
        // The original fox color from the vector artwork, not just a
        // different flat opaque canvas. Both retain an opaque neutral edge.
        for bytes in [closed,open] {
            XCTAssertTrue(stride(from:0,to:bytes.count,by:4).contains {
                let i: Int = $0
                let b: UInt8 = bytes[i]
                let g: UInt8 = bytes[i + 1]
                let r: UInt8 = bytes[i + 2]
                return b == 43 && g == 110 && r == 242
            })
            XCTAssertTrue(stride(from:0,to:bytes.count,by:4).contains {
                let i: Int = $0
                let b: UInt8 = bytes[i]
                let g: UInt8 = bytes[i + 1]
                let r: UInt8 = bytes[i + 2]
                return b == 33 && g == 59 && r == 184
            })
            XCTAssertEqual(Array(bytes.prefix(4)),[26,19,14,255])
            XCTAssertEqual(Array(bytes.suffix(4)),[26,19,14,255])
        }
    }

    func testActualPolicyPoseTranslationAndRollAreRendered() throws {
        let left=try NativeCircleMaskSoftwareRasterizer.render(effect(jaw:0.5,centerX:0.35))
        let right=try NativeCircleMaskSoftwareRasterizer.render(effect(jaw:0.5,centerX:0.65))
        let tilted=try NativeCircleMaskSoftwareRasterizer.render(effect(jaw:0.5,centerX:0.65,roll:0.3))
        assertOpaque(left); assertOpaque(right); assertOpaque(tilted)
        func centroid(_ pixels:[UInt8]) -> Double? {
            guard pixels.count==side*side*4 else { return nil }
            var sum=0,count=0
            for i in stride(from:0,to:pixels.count,by:4) {
                if pixels[i] != 26 || pixels[i+1] != 19 || pixels[i+2] != 14 {
                    sum+=(i/4)%side; count+=1
                }
            }
            return count>0 ? Double(sum)/Double(count):nil
        }
        let lx=try XCTUnwrap(centroid(left)),rx=try XCTUnwrap(centroid(right))
        XCTAssertGreaterThan(rx-lx,100)
        XCTAssertNotEqual(tilted,right)
    }
}
