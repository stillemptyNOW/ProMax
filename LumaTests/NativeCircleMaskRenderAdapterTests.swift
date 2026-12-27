#if canImport(Vision) && canImport(CoreImage) && canImport(CoreVideo)
import XCTest
import Foundation
import CoreVideo
@testable import ProMax

// Apple-SDK tests for the actual adapter, no camera/microphone/real face.
// Not runnable on the Linux policy harness.
final class NativeCircleMaskRenderAdapterTests: XCTestCase {
    private let permission = CircleMaskPermission(camera:true,microphone:true,foreground:true,scopeCurrent:true)
    private let scope = CircleMaskScope(owner:1,generation:1,chat:2)!
    private let format = CircleMaskFrameFormat(width:480,height:480,orientation:.up)!

    private enum BufferFailure:Error { case creation(CVReturn), lock(CVReturn), layout }

    private func makeRenderer() throws -> NativeCircleMaskRenderer {
        #if targetEnvironment(simulator)
        NSLog("Native mask test: constructing actual Swift software renderer")
        let renderer=try NativeCircleMaskRenderer(backend:.cpu)
        NSLog("Native mask test: software renderer constructed")
        return renderer
        #else
        return try NativeCircleMaskRenderer()
        #endif
    }

    private func buffer(side: Int = 480) throws -> CVPixelBuffer {
        var value: CVPixelBuffer?
        var attributes: [String:Any] = [kCVPixelBufferCGImageCompatibilityKey as String:true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String:true]
        // The CPU simulator path does not require IOSurface or a Metal
        // destination. Physical-device execution retains the original
        // IOSurface buffer and default GPU renderer.
        #if !targetEnvironment(simulator)
        attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
        #endif
        NSLog("Native mask test: allocating synthetic BGRA target")
        let status=CVPixelBufferCreate(kCFAllocatorDefault,side,side,kCVPixelFormatType_32BGRA,
                                       attributes as CFDictionary,&value)
        guard status == kCVReturnSuccess else { throw BufferFailure.creation(status) }
        let buffer=try XCTUnwrap(value)
        NSLog("Native mask test: synthetic BGRA target allocated")
        return buffer
    }

    private func bytes(_ buffer: CVPixelBuffer) throws -> [UInt8] {
        let status=CVPixelBufferLockBaseAddress(buffer,.readOnly)
        guard status == kCVReturnSuccess else { throw BufferFailure.lock(status) }
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        let address = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer)*4
        let height = CVPixelBufferGetHeight(buffer)
        let (required,overflow)=stride.multipliedReportingOverflow(by:height)
        guard width>0,height>0,stride>=width,!overflow,required>0,
              CVPixelBufferGetDataSize(buffer)>=required else { throw BufferFailure.layout }
        var pixels=[UInt8]()
        pixels.reserveCapacity(width*height)
        for row in 0..<height {
            pixels.append(contentsOf:UnsafeRawBufferPointer(start:address.advanced(by:row*stride),count:width))
        }
        return pixels
    }

    private func fillSyntheticSentinel(_ buffer: CVPixelBuffer) throws {
        let status=CVPixelBufferLockBaseAddress(buffer,[])
        guard status == kCVReturnSuccess else { throw BufferFailure.lock(status) }
        defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        let address = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to:UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let (required,overflow)=stride.multipliedReportingOverflow(by:CVPixelBufferGetHeight(buffer))
        guard stride>=CVPixelBufferGetWidth(buffer)*4,!overflow,required>0,
              CVPixelBufferGetDataSize(buffer)>=required else { throw BufferFailure.layout }
        for y in 0..<CVPixelBufferGetHeight(buffer) {
            for x in 0..<CVPixelBufferGetWidth(buffer) {
                let offset = y*stride+x*4
                address[offset] = 255; address[offset+1] = 0
                address[offset+2] = 255; address[offset+3] = 0
            }
        }
    }

    private func assertOpaque(_ pixels:[UInt8],file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertEqual(pixels.count,480*480*4,file:file,line:line)
        XCTAssertTrue(stride(from:3,to:pixels.count,by:4).allSatisfy{pixels[$0]==255},file:file,line:line)
    }

    private func assertOpaqueUniform(_ pixels:[UInt8],file:StaticString=#filePath,line:UInt=#line) {
        assertOpaque(pixels,file:file,line:line)
        guard pixels.count==480*480*4 else { return }
        // Check every channel of every actual pixel using one linear scan,
        // without 230,400 temporary ArraySlices in the Debug test runner.
        let b=pixels[0],g=pixels[1],r=pixels[2],a=pixels[3]
        XCTAssertTrue(stride(from:0,to:pixels.count,by:4).allSatisfy {
            pixels[$0]==b && pixels[$0+1]==g && pixels[$0+2]==r && pixels[$0+3]==a
        },"Cover must be a uniform real buffer, not residual pixels",file:file,line:line)
    }

    func testOriginalFoxAndCoverRenderFullyOpaqueSyntheticBuffers() throws {
        var policy = NativeCircleMaskPolicy()
        let lease = try XCTUnwrap(policy.start(scope:scope,explicitOptIn:true,permission:permission))
        let first = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:100),
                        lease:lease,nowNS:100,permission:permission))
        let renderer = try makeRenderer()
        let dst = try buffer()
        try fillSyntheticSentinel(dst)
        NSLog("Native mask test: drawing opaque cover")
        try renderer.render(first.plan,into:dst)
        NSLog("Native mask test: opaque cover rendered; reading actual BGRA bytes")
        let cover = try bytes(dst)
        assertOpaqueUniform(cover)
        XCTAssertTrue(policy.consumeOutput(first.plan,lease:lease,nowNS:101,permission:permission))

        let face = CircleMaskObservation(x:0.25,y:0.25,width:0.5,height:0.5,
                                        confidence:0.98,rollRadians:0,jaw:0.5)
        XCTAssertTrue(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:face,
                                              nowNS:102,permission:permission))
        let tracked = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:40_000_000),
                            lease:lease,nowNS:40_000_000,permission:permission))
        NSLog("Native mask test: drawing actual tracked fox")
        try renderer.render(tracked.plan,into:dst)
        let avatar = try bytes(dst)
        XCTAssertNotEqual(cover,avatar)
        assertOpaque(avatar)
        XCTAssertTrue(policy.consumeOutput(tracked.plan,lease:lease,nowNS:40_000_001,permission:permission))

        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(tracked.analysis),observation:nil,
                                               nowNS:40_000_002,permission:permission))
        let lost = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:80_000_000),
                        lease:lease,nowNS:80_000_000,permission:permission))
        try fillSyntheticSentinel(dst)
        NSLog("Native mask test: drawing lost-tracking cover")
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
        let renderer=try makeRenderer()
        NSLog("Native mask test: drawing opaque blank cover")
        try renderer.render(first.plan,into:dst)
        NSLog("Native mask test: opaque blank rendered; reading actual BGRA bytes")
        let blank=try bytes(dst)
        assertOpaqueUniform(blank)
        NSLog("Native mask test: invoking actual Vision blank-image analysis")
        #if targetEnvironment(simulator)
        let cpuOnly=true
        #else
        let cpuOnly=false
        #endif
        // analyze() throws if Vision cannot execute or return results. A
        // genuine no-face result is required; a caught error is not PASS.
        let detected = try NativeCircleMaskVisionAnalyzer.analyze(dst,
            ticket:try XCTUnwrap(first.analysis),cpuOnly:cpuOnly)
        XCTAssertNil(detected)
        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:detected,
                                               nowNS:101,permission:permission))
        let next = try XCTUnwrap(policy.prepare(.init(format:format,timestampNS:200),
                        lease:lease,nowNS:200,permission:permission))
        XCTAssertEqual(next.plan.effect,.cover)
    }
}
#endif
