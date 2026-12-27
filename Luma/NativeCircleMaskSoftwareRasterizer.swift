import Foundation

// Real bounded, source-free CPU renderer. It uses no Apple GPU, Core Image,
// Core Graphics or camera input. The original fox geometry in foxArtwork()
// is reproduced here, in the same layer order and sRGB color values. The
// fixed-size software path is independently testable on non-Apple hosts.
enum NativeCircleMaskSoftwareRasterizer {
    static let dimension = 480
    private static let assetDimension = 512

    enum Failure: Error { case invalidPose }

    private struct Pixel {
        let b:UInt8
        let g:UInt8
        let r:UInt8
        init(red:Double,green:Double,blue:Double) {
            b=UInt8((blue*255).rounded())
            g=UInt8((green*255).rounded())
            r=UInt8((red*255).rounded())
        }
    }

    static func render(_ effect:CircleMaskEffect) throws -> [UInt8] {
        let side=Self.dimension
        let background:Pixel
        switch effect {
        case .cover: background=Pixel(red:0.085,green:0.09,blue:0.11)
        case .fox: background=Pixel(red:0.055,green:0.075,blue:0.10)
        }
        // Exactly 480x480 packed BGRA, every pixel including background
        // is fully opaque. This intermediate contains no source imagery.
        var output=[UInt8](repeating:255,count:side*side*4)
        for i in stride(from:0,to:output.count,by:4) {
            output[i]=background.b; output[i+1]=background.g; output[i+2]=background.r
        }
        guard case .fox(let pose)=effect else { return output }

        let asset=Double(assetDimension)
        let scale=pose.scale*Double(side)/asset
        guard [pose.x,pose.y,pose.rollRadians,scale].allSatisfy(\.isFinite),
              (0...1).contains(pose.x),(0...1).contains(pose.y),scale>0 else {
            throw Failure.invalidPose
        }
        let sprite=foxArtwork(mouthOpen:pose.mouthOpen)
        let c=cos(pose.rollRadians),s=sin(pose.rollRadians)
        let cx=pose.x*Double(side),cy=pose.y*Double(side)
        for row in 0..<side {
            // Packed video rows start at the top; Vision/fox coordinates
            // start at the bottom. Inverse the original CI transform.
            let dy=Double(side)-Double(row)-0.5-cy
            for col in 0..<side {
                let dx=Double(col)+0.5-cx
                let x=(c*dx+s*dy)/scale+asset/2
                let y=(-s*dx+c*dy)/scale+asset/2
                guard x>=0,x<asset,y>=0,y<asset,
                      let pixel=sprite[Int(y)*assetDimension+Int(x)] else { continue }
                let i=(row*side+col)*4
                output[i]=pixel.b; output[i+1]=pixel.g; output[i+2]=pixel.r
            }
        }
        return output
    }

    // Fixed 512x512 scratch sprite. Only opaque original color layers are
    // stored; transparent pixels leave the already-opaque canvas intact.
    private static func foxArtwork(mouthOpen:Bool) -> [Pixel?] {
        let n=assetDimension
        var pixels=[Pixel?](repeating:nil,count:n*n)
        let rust = Pixel(red:0.72,green:0.23,blue:0.13)
        let fox = Pixel(red:0.95,green:0.43,blue:0.17)
        let gold = Pixel(red:0.99,green:0.60,blue:0.28)
        let cream = Pixel(red:1.0,green:0.91,blue:0.76)
        let sand = Pixel(red:0.93,green:0.76,blue:0.59)
        let ink = Pixel(red:0.15,green:0.10,blue:0.13)
        let ear = Pixel(red:0.85,green:0.46,blue:0.42)
        let tongue = Pixel(red:0.94,green:0.43,blue:0.43)

        func paint(_ minX:Double,_ minY:Double,_ maxX:Double,_ maxY:Double,
                   _ color:Pixel,inside:(Double,Double)->Bool) {
            let left=max(0,Int(floor(minX))),right=min(n,Int(ceil(maxX)))
            let bottom=max(0,Int(floor(minY))),top=min(n,Int(ceil(maxY)))
            guard left<right,bottom<top else { return }
            for y in bottom..<top {
                for x in left..<right where inside(Double(x)+0.5,Double(y)+0.5) {
                    pixels[y*n+x]=color
                }
            }
        }
        func poly(_ points:[(Double,Double)],_ color:Pixel) {
            guard points.count>=3,let minX=points.map({$0.0}).min(),let maxX=points.map({$0.0}).max(),
                  let minY=points.map({$0.1}).min(),let maxY=points.map({$0.1}).max() else { return }
            paint(minX,minY,maxX,maxY,color) { x,y in
                var inside=false
                var previous=points[points.count-1]
                for point in points {
                    if (point.1>y) != (previous.1>y),
                       x < (previous.0-point.0)*(y-point.1)/(previous.1-point.1)+point.0 {
                        inside.toggle()
                    }
                    previous=point
                }
                return inside
            }
        }
        func ellipse(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ color:Pixel) {
            paint(x,y,x+w,y+h,color) { px,py in
                let dx=(px-(x+w/2))/(w/2),dy=(py-(y+h/2))/(h/2)
                return dx*dx+dy*dy<=1
            }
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
        return pixels
    }
}
