#if canImport(Vision) && canImport(CoreImage) && canImport(CoreVideo)
import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
import Vision

// A standalone worker adapter, not a camera/session owner. The caller must
// run only the ticket from NativeCircleMaskPolicy on its bounded worker and
// return every completion (including nil on error/cancel) to the capture
// queue. Source pixels and VN observations are never cached here.
enum NativeCircleMaskVisionAnalyzer {
    enum Failure:Error { case incompatibleInput, missingResults }

    // The worker-facing API still fails closed on any Vision error. Tests
    // use analyze() to distinguish a genuine no-face result from a failed
    // request; nil due to an unavailable model must not masquerade as PASS.
    static func estimate(_ buffer: CVPixelBuffer,
                         ticket: CircleMaskAnalysisTicket) -> CircleMaskObservation? {
        try? analyze(buffer,ticket:ticket)
    }

    static func analyze(_ buffer: CVPixelBuffer,ticket: CircleMaskAnalysisTicket,
                        cpuOnly:Bool = false) throws -> CircleMaskObservation? {
        let format = ticket.frame.format
        guard CVPixelBufferGetWidth(buffer) == format.width,
              CVPixelBufferGetHeight(buffer) == format.height,
              let orientation = CGImagePropertyOrientation(rawValue:format.orientation.rawValue) else {
            throw Failure.incompatibleInput
        }
        let request = VNDetectFaceLandmarksRequest()
        // Explicit CPU scheduling is useful for actual headless simulator
        // inference; production workers retain Vision's default selection.
        if cpuOnly { request.usesCPUOnly = true }
        let handler = VNImageRequestHandler(cvPixelBuffer:buffer,orientation:orientation,options:[:])
        try handler.perform([request])
        guard let faces = request.results else { throw Failure.missingResults }
        // Never pick a bystander's face or infer a pose from ambiguous input.
        guard faces.count == 1, let face = faces.first else { return nil }
        let box = face.boundingBox
        // A lightweight mouth-aspect estimate for a stylized expression,
        // not an ARKit blendshape or biometric measurement. Missing points
        // leave the mouth neutral; the avatar remains fully opaque.
        let lips = face.landmarks?.innerLips?.normalizedPoints ?? []
        let jaw: Double
        if let minX = lips.map(\.x).min(), let maxX = lips.map(\.x).max(),
           let minY = lips.map(\.y).min(), let maxY = lips.map(\.y).max(),
           maxX > minX, [minX,maxX,minY,maxY].allSatisfy(\.isFinite) {
            jaw = min(1,max(0,Double((maxY-minY)/(maxX-minX))))
        } else { jaw = 0 }
        return CircleMaskObservation(x:Double(box.minX),y:Double(box.minY),
            width:Double(box.width),height:Double(box.height),
            confidence:Double(face.confidence),rollRadians:face.roll?.doubleValue ?? 0,jaw:jaw)
    }
}

enum NativeCircleMaskRenderFailure: Error {
    case unavailable
    case incompatibleDestination
    case unavailableDestination
}

// Actual offscreen vector-image composition into a caller-owned square
// buffer. There is *no source camera buffer argument* here: both tracked
// and lost-face output are opaque, original artwork. It is not Apple's
// Memoji/FaceTime model, a privacy guarantee for other app features, or a
// measured realtime renderer. Construct once on the render queue.
// Future recorder wiring must render into its bounded pool, revalidate the
// exact plan with consumeOutput, then deliver that SAME completed buffer to
// preview + writer, or drop it. Never show a raw camera preview in mask mode.
final class NativeCircleMaskRenderer {
    static let dimension = 480
    private static let assetDimension = 512
    enum Backend { case gpu, cpu }
    private enum Engine {
        case coreImage(CIContext,closed:CIImage,open:CIImage)
        case coreGraphics
    }
    private let engine:Engine
    private let colorSpace: CGColorSpace
    private let closedFox: CGImage
    private let openFox: CGImage
    // BGRA scanline of a neutral, fully opaque fallback; copied before any
    // GPU work so recycled targets cannot expose an earlier frame if render
    // fails. The destination pool must also be dedicated to mask output.
    private let neutralRow = Array(repeating:[UInt8(28),23,22,255],count:480).flatMap { $0 }

    init(backend:Backend = .gpu) throws {
        guard let space = CGColorSpace(name:CGColorSpace.sRGB),
              let closed = Self.foxArtwork(mouthOpen:false,colorSpace:space),
              let open = Self.foxArtwork(mouthOpen:true,colorSpace:space) else {
            throw NativeCircleMaskRenderFailure.unavailable
        }
        colorSpace = space
        closedFox = closed
        openFox = open
        switch backend {
        case .gpu:
            // Same cached Core Image GPU pipeline as the original adapter.
            engine = .coreImage(CIContext(options:[.useSoftwareRenderer:false]),
                                closed:CIImage(cgImage:closed),open:CIImage(cgImage:open))
        case .cpu:
            // Actual Core Graphics composition into locked BGRA memory, not
            // a mock, a screenshot substitute or a raw-camera fallback.
            // No CIContext/Metal device is initialized for this backend.
            engine = .coreGraphics
        }
    }

    func render(_ plan: CircleMaskPlan, into target: CVPixelBuffer) throws {
        let side = CGFloat(Self.dimension)
        guard CVPixelBufferGetWidth(target) == Self.dimension,
              CVPixelBufferGetHeight(target) == Self.dimension,
              CVPixelBufferGetPixelFormatType(target) == kCVPixelFormatType_32BGRA else {
            throw NativeCircleMaskRenderFailure.incompatibleDestination
        }
        try clearDestination(target)
        let extent = CGRect(x:0,y:0,width:side,height:side)
        // Always start with an opaque full-frame canvas. Loss or absence of
        // tracking is visually neutral and never exposes a person's face.
        switch engine {
        case .coreImage(let context,let closed,let open):
            let image:CIImage
            switch plan.effect {
            case .cover:
                image = CIImage(color:CIColor(red:0.085,green:0.09,blue:0.11,alpha:1))
                    .cropped(to:extent)
            case .fox(let pose):
                let canvas = CIImage(color:CIColor(red:0.055,green:0.075,blue:0.10,alpha:1))
                    .cropped(to:extent)
                let sprite = pose.mouthOpen ? open : closed
                let asset = CGFloat(Self.assetDimension)
                let size = CGFloat(pose.scale)*side/asset
                let placed = sprite
                    .transformed(by:CGAffineTransform(translationX:-asset/2,y:-asset/2))
                    .transformed(by:CGAffineTransform(scaleX:size,y:size))
                    .transformed(by:CGAffineTransform(rotationAngle:CGFloat(pose.rollRadians)))
                    .transformed(by:CGAffineTransform(translationX:CGFloat(pose.x)*side,
                                                        y:CGFloat(pose.y)*side))
                image = placed.composited(over:canvas).cropped(to:extent)
            }
            context.render(image,to:target,bounds:extent,colorSpace:colorSpace)
        case .coreGraphics:
            try renderCPU(plan,into:target,extent:extent)
        }
    }

    private func renderCPU(_ plan:CircleMaskPlan,into target:CVPixelBuffer,extent:CGRect) throws {
        // clearDestination already replaced recycled pixels with an opaque
        // cover. A failed lock/context throws, never exposes stale data.
        guard CVPixelBufferLockBaseAddress(target,[]) == kCVReturnSuccess else {
            throw NativeCircleMaskRenderFailure.unavailableDestination
        }
        defer { CVPixelBufferUnlockBaseAddress(target,[]) }
        let stride = CVPixelBufferGetBytesPerRow(target)
        guard stride >= Self.dimension*4,let base = CVPixelBufferGetBaseAddress(target),
              let ctx = CGContext(data:base,width:Self.dimension,height:Self.dimension,bitsPerComponent:8,
                                  bytesPerRow:stride,space:colorSpace,
                                  bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            throw NativeCircleMaskRenderFailure.unavailableDestination
        }
        ctx.setBlendMode(.copy)
        switch plan.effect {
        case .cover:
            ctx.setFillColor(CGColor(red:0.085,green:0.09,blue:0.11,alpha:1))
            ctx.fill(extent)
        case .fox(let pose):
            ctx.setFillColor(CGColor(red:0.055,green:0.075,blue:0.10,alpha:1))
            ctx.fill(extent)
            ctx.setBlendMode(.normal)
            ctx.interpolationQuality = .high
            let side = CGFloat(Self.dimension),asset = CGFloat(Self.assetDimension)
            let size = CGFloat(pose.scale)*side/asset
            ctx.saveGState()
            ctx.translateBy(x:CGFloat(pose.x)*side,y:CGFloat(pose.y)*side)
            ctx.rotate(by:CGFloat(pose.rollRadians))
            ctx.scaleBy(x:size,y:size)
            ctx.translateBy(x:-asset/2,y:-asset/2)
            ctx.draw(pose.mouthOpen ? openFox:closedFox,in:CGRect(x:0,y:0,width:asset,height:asset))
            ctx.restoreGState()
        }
        ctx.flush()
    }

    private func clearDestination(_ target: CVPixelBuffer) throws {
        guard !CVPixelBufferIsPlanar(target), CVPixelBufferLockBaseAddress(target,[]) == kCVReturnSuccess else {
            throw NativeCircleMaskRenderFailure.unavailableDestination
        }
        defer { CVPixelBufferUnlockBaseAddress(target,[]) }
        let stride = CVPixelBufferGetBytesPerRow(target)
        guard stride >= neutralRow.count, let base = CVPixelBufferGetBaseAddress(target) else {
            throw NativeCircleMaskRenderFailure.unavailableDestination
        }
        neutralRow.withUnsafeBytes { source in
            guard let from = source.baseAddress else { return }
            for row in 0..<Self.dimension {
                base.advanced(by:row*stride).copyMemory(from:from,byteCount:source.count)
            }
        }
    }

    // Original, programmatically authored vector fox: polygon ears/cheek
    // planes, a cream muzzle and separate mouth states. No imported model,
    // trademarked character, proprietary source or face texture.
    private static func foxArtwork(mouthOpen: Bool, colorSpace: CGColorSpace) -> CGImage? {
        let n = Self.assetDimension
        guard let ctx = CGContext(data:nil,width:n,height:n,bitsPerComponent:8,
                                  bytesPerRow:n*4,space:colorSpace,
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x:0,y:0,width:CGFloat(n),height:CGFloat(n)))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let rust = CGColor(red:0.72,green:0.23,blue:0.13,alpha:1)
        let fox = CGColor(red:0.95,green:0.43,blue:0.17,alpha:1)
        let gold = CGColor(red:0.99,green:0.60,blue:0.28,alpha:1)
        let cream = CGColor(red:1.0,green:0.91,blue:0.76,alpha:1)
        let sand = CGColor(red:0.93,green:0.76,blue:0.59,alpha:1)
        let ink = CGColor(red:0.15,green:0.10,blue:0.13,alpha:1)
        let ear = CGColor(red:0.85,green:0.46,blue:0.42,alpha:1)
        let tongue = CGColor(red:0.94,green:0.43,blue:0.43,alpha:1)

        func poly(_ points: [(CGFloat,CGFloat)], _ color: CGColor) {
            guard let first = points.first else { return }
            ctx.setFillColor(color)
            ctx.beginPath()
            ctx.move(to:CGPoint(x:first.0,y:first.1))
            for p in points.dropFirst() { ctx.addLine(to:CGPoint(x:p.0,y:p.1)) }
            ctx.closePath()
            ctx.fillPath()
        }
        func ellipse(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ color: CGColor) {
            ctx.setFillColor(color)
            ctx.fillEllipse(in:CGRect(x:x,y:y,width:w,height:h))
        }

        // Ears and cheek silhouette.
        poly([(92,260),(69,461),(187,361),(212,297)],rust)
        poly([(420,260),(443,461),(325,361),(300,297)],rust)
        poly([(100,288),(90,427),(177,351)],fox)
        poly([(412,288),(422,427),(335,351)],fox)
        poly([(111,319),(101,406),(163,353)],ear)
        poly([(401,319),(411,406),(349,353)],ear)
        poly([(256,382),(161,348),(115,299),(58,231),(116,190),
              (90,148),(168,147),(206,87),(256,62),(306,87),
              (344,147),(422,148),(396,190),(454,231),(397,299),(351,348)],fox)
        poly([(256,382),(161,348),(115,299),(58,231),(181,260),(256,210)],gold)
        poly([(256,382),(351,348),(397,299),(454,231),(331,260),(256,210)],rust)
        poly([(256,382),(210,293),(256,210),(302,293)],gold)
        // Soft cream muzzle / asymmetric low-poly cheek planes.
        poly([(58,231),(158,226),(220,171),(256,143),(256,62),(206,87),
              (168,147),(90,148),(116,190)],cream)
        poly([(454,231),(354,226),(292,171),(256,143),(256,62),(306,87),
              (344,147),(422,148),(396,190)],sand)
        ellipse(175,133,162,100,cream)
        // Eyes; a small highlight and cheek marks are original stylization.
        ellipse(153,265,50,43,ink)
        ellipse(309,265,50,43,ink)
        ellipse(168,289,12,12,cream)
        ellipse(324,289,12,12,cream)
        ellipse(238,179,36,24,ink)
        if mouthOpen {
            ellipse(235,123,42,45,ink)
            ellipse(243,126,26,15,tongue)
        } else {
            poly([(233,146),(256,139),(279,146),(256,132)],ink)
        }
        return ctx.makeImage()
    }
}
#endif
