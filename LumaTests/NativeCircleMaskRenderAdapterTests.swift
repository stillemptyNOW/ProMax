#if canImport(Vision) && canImport(CoreImage) && canImport(CoreVideo)
import XCTest
import CoreVideo
@testable import ProMax

// Apple-SDK tests for the actual adapter, no camera/microphone/real face.
// Not runnable on the Linux policy harness.
final class NativeCircleMaskRenderAdapterTests: XCTestCase {
    private let permission = CircleMaskPermission(camera:true,microphone:true,foreground:true,scopeCurrent:true)
    private let scope = CircleMaskScope(owner:1,generation:1,chat:2)!
    private let format = CircleMaskFrameFormat(width:480,height:480,orientation:.up)!

    private func buffer(side: Int = 480) throws -> CVPixelBuffer {
        var value: CVPixelBuffer?
        let attributes: [String:Any] = [kCVPixelBufferIOSurfacePropertiesKey as String:[:],
            kCVPixelBufferCGBitmapContextCompatibilityKey as String:true]
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault,side,side,kCVPixelFormatType_32BGRA,
                                           attributes as CFDictionary,&value),kCVReturnSuccess)
        return try XCTUnwrap(value)
    }

    private func bytes(_ buffer: CVPixelBuffer) throws -> [UInt8] {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer,.readOnly),kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        let address = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer)*4
        let height = CVPixelBufferGetHeight(buffer)
        return (0..<height).flatMap { row in
            Array(UnsafeRawBufferPointer(start:address.advanced(by:row*stride),count:width))
        }
    }

    private func fillSyntheticSentinel(_ buffer: CVPixelBuffer) throws {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer,[]),kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        let address = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to:UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<CVPixelBufferGetHeight(buffer) {
            for x in 0..<CVPixelBufferGetWidth(buffer) {
                let offset = y*stride+x*4
                address[offset] = 255; address[offset+1] = 0
                address[offset+2] = 255; address[offset+3] = 0
            }
        }
    }

    func testOriginalFoxAndCoverRenderFullyOpaqueSyntheticBuffers() throws {
        var policy = NativeCircleMaskPolicy()
        let lease = try XCTUnwrap(policy.start(scope:scope,explicitOptIn:true,permission:permission))
        let first = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:100),
                        lease:lease,nowNS:100,permission:permission))
        let renderer = try NativeCircleMaskRenderer()
        let dst = try buffer()
        try fillSyntheticSentinel(dst)
        try renderer.render(first.plan,into:dst)
        let cover = try bytes(dst)
        XCTAssertTrue(stride(from:3,to:cover.count,by:4).allSatisfy{cover[$0] == 255})
        XCTAssertTrue(policy.consumeOutput(first.plan,lease:lease,nowNS:101,permission:permission))

        let face = CircleMaskObservation(x:0.25,y:0.25,width:0.5,height:0.5,
                                        confidence:0.98,rollRadians:0,jaw:0.5)
        XCTAssertTrue(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:face,
                                              nowNS:102,permission:permission))
        let tracked = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:40_000_000),
                            lease:lease,nowNS:40_000_000,permission:permission))
        try renderer.render(tracked.plan,into:dst)
        let avatar = try bytes(dst)
        XCTAssertNotEqual(cover,avatar)
        XCTAssertTrue(stride(from:3,to:avatar.count,by:4).allSatisfy{avatar[$0] == 255})
        XCTAssertTrue(policy.consumeOutput(tracked.plan,lease:lease,nowNS:40_000_001,permission:permission))

        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(tracked.analysis),observation:nil,
                                               nowNS:40_000_002,permission:permission))
        let lost = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:80_000_000),
                        lease:lease,nowNS:80_000_000,permission:permission))
        try fillSyntheticSentinel(dst)
        try renderer.render(lost.plan,into:dst)
        XCTAssertEqual(try bytes(dst),cover,"Loss must return the same fully opaque neutral cover")
        let incompatible = try buffer(side:256)
        XCTAssertThrowsError(try renderer.render(lost.plan,into:incompatible))
    }

    func testBlankSyntheticImageDoesNotFabricateFace() throws {
        var policy = NativeCircleMaskPolicy()
        let lease = try XCTUnwrap(policy.start(scope:scope,explicitOptIn:true,permission:permission))
        let first = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:100),
                        lease:lease,nowNS:100,permission:permission))
        let dst = try buffer()
        // Generate a guaranteed opaque, uniform synthetic image with the
        // actual adapter, rather than passing uninitialized camera-like bytes.
        try NativeCircleMaskRenderer().render(first.plan,into:dst)
        let detected = NativeCircleMaskVisionAnalyzer.estimate(dst,ticket:try XCTUnwrap(first.analysis))
        XCTAssertNil(detected)
        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:detected,
                                               nowNS:101,permission:permission))
        let next = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:200),
                        lease:lease,nowNS:200,permission:permission))
        XCTAssertEqual(next.plan.effect,.cover)
    }
}
#endif
