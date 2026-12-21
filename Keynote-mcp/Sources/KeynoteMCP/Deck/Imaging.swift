import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Renders pictures exactly as placed: cover-cropped or contained, with real rounded corners.
enum Imaging {
    struct Output { var data: Data; var ext: String }

    static func render(path: String, frameW: Double, frameH: Double, fit: String, focus: (x: Double, y: Double), radius: Double) throws -> Output {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw KeynoteMCPError("Can't read image: \(path)") }
        // target pixels: 2x the frame, long side capped for speed and file size
        let k = min(2.0, 2400 / max(frameW, frameH))
        let tw = max(2, Int((frameW * k).rounded())), th = max(2, Int((frameH * k).rounded()))
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 3200, kCGImageSourceShouldCacheImmediately: true]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { throw KeynoteMCPError("Can't decode image: \(path)") }
        let iw = Double(img.width), ih = Double(img.height)

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw KeynoteMCPError("Out of memory rendering \(path)") }
        ctx.interpolationQuality = .high
        // the rect the picture occupies inside the target
        var dest = CGRect(x: 0, y: 0, w: tw, h: th)
        var drawn = CGRect(x: 0, y: 0, width: Double(tw), height: Double(th))
        if fit == "contain" {
            let sc = min(Double(tw) / iw, Double(th) / ih)
            let w = iw * sc, h = ih * sc
            drawn = CGRect(x: (Double(tw) - w) / 2, y: (Double(th) - h) / 2, width: w, height: h)
            dest = drawn
        } else {
            let sc = max(Double(tw) / iw, Double(th) / ih)
            let w = iw * sc, h = ih * sc
            // CoreGraphics origin is bottom-left; focus.y is measured from the top
            drawn = CGRect(x: -(w - Double(tw)) * focus.x, y: -(h - Double(th)) * (1 - focus.y), width: w, height: h)
        }
        let r = min(radius * k, min(dest.width, dest.height) / 2)
        if r > 0.5 {
            ctx.addPath(CGPath(roundedRect: dest, cornerWidth: r, cornerHeight: r, transform: nil)); ctx.clip()
        }
        ctx.draw(img, in: drawn)
        guard let out = ctx.makeImage() else { throw KeynoteMCPError("Render failed: \(path)") }
        let needsAlpha = r > 0.5 || fit == "contain"
        let data = NSMutableData()
        let type: CFString = needsAlpha ? UTType.png.identifier as CFString : UTType.jpeg.identifier as CFString
        guard let dst = CGImageDestinationCreateWithData(data, type, 1, nil) else { throw KeynoteMCPError("Encoder unavailable") }
        let props: [CFString: Any] = needsAlpha ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.92]
        CGImageDestinationAddImage(dst, needsAlpha ? out : flatten(out, space: space), props as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw KeynoteMCPError("Encode failed: \(path)") }
        return Output(data: data as Data, ext: needsAlpha ? "png" : "jpg")
    }

    private static func flatten(_ img: CGImage, space: CGColorSpace) -> CGImage {
        guard let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return c.makeImage() ?? img
    }
}

private extension CGRect {
    init(x: Int, y: Int, w: Int, h: Int) { self.init(x: Double(x), y: Double(y), width: Double(w), height: Double(h)) }
}
