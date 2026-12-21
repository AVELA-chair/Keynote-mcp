import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Renders pictures exactly as placed: cover-cropped or contained, with real rounded corners.
enum Imaging {
    struct Output {
        var data: Data; var ext: String
        var animated = false
        var crop = (l: 0.0, t: 0.0, r: 0.0, b: 0.0)        // fractions of the source cropped away (cover)
        var inner = (x: 0.0, y: 0.0, w: 1.0, h: 1.0)       // fractions of the frame the picture occupies (contain)
        var radius = 0.0                                   // corner radius in points
    }

    /// Animated GIFs are embedded untouched (re-rendering would flatten them to the first frame); the picture shape does the crop and rounding.
    private static func animatedGIF(_ src: CGImageSource, url: URL, frameW: Double, frameH: Double, fit: String, focus: (x: Double, y: Double), radius: Double) throws -> Output? {
        guard (CGImageSourceGetType(src) as String?) == UTType.gif.identifier, CGImageSourceGetCount(src) > 1,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let iw = props[kCGImagePropertyPixelWidth] as? Double, let ih = props[kCGImagePropertyPixelHeight] as? Double, iw > 0, ih > 0 else { return nil }
        var o = Output(data: try Data(contentsOf: url), ext: "gif", animated: true)
        let fa = frameW / max(1, frameH), ia = iw / ih
        if fit == "contain" {
            if ia > fa { let h = fa / ia; o.inner = (0, (1 - h) / 2, 1, h) } else { let w = ia / fa; o.inner = ((1 - w) / 2, 0, w, 1) }
            o.radius = min(radius, min(o.inner.w * frameW, o.inner.h * frameH) / 2)
        } else {
            if ia > fa { let total = 1 - fa / ia; o.crop = (total * focus.x, 0, total * (1 - focus.x), 0) }
            else { let total = 1 - ia / fa; o.crop = (0, total * focus.y, 0, total * (1 - focus.y)) }
            o.radius = min(radius, min(frameW, frameH) / 2)
        }
        return o
    }

    static func render(path: String, frameW: Double, frameH: Double, fit: String, focus: (x: Double, y: Double), radius: Double) throws -> Output {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw KeynoteMCPError("Can't read image: \(path)") }
        if let gif = try animatedGIF(src, url: url, frameW: frameW, frameH: frameH, fit: fit, focus: focus, radius: radius) { return gif }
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
