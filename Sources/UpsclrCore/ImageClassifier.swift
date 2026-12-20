import CoreGraphics
import Foundation
import ImageIO

public struct ImageClassification: Equatable, Sendable {
    public let recommendedPreset: UpscalePreset
    public let reason: String

    public init(recommendedPreset: UpscalePreset, reason: String) {
        self.recommendedPreset = recommendedPreset
        self.reason = reason
    }
}

public enum ImageClassifier {
    public static func classify(_ loaded: LoadedImage) -> ImageClassification {
        // 1. Real camera EXIF strongly indicates photography
        if hasCameraEXIF(loaded.metadata) {
            return ImageClassification(recommendedPreset: .photo, reason: "Camera EXIF metadata")
        }

        // 2. Fast 128x128 raster analysis (runs in ~1-3 ms on Apple Silicon)
        let sampleSize = 128
        let srcW = max(1, loaded.width)
        let srcH = max(1, loaded.height)
        let aspect = Double(srcW) / Double(srcH)
        let w = aspect >= 1.0 ? sampleSize : max(16, Int((Double(sampleSize) * aspect).rounded()))
        let h = aspect >= 1.0 ? max(16, Int((Double(sampleSize) / aspect).rounded())) : sampleSize

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let drew = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: srgb,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(loaded.cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }

        guard drew else {
            return ImageClassification(recommendedPreset: .universal, reason: "Mixed content")
        }

        let totalPixels = w * h
        var transparentPixels = 0
        var luma = [Int](repeating: 0, count: totalPixels)
        var buckets = Set<UInt16>()
        buckets.reserveCapacity(512)

        for i in 0..<totalPixels {
            let base = i * 4
            let a = Int(rgba[base + 3])
            if a < 245 {
                transparentPixels += 1
            }
            let r = Int(rgba[base])
            let g = Int(rgba[base + 1])
            let b = Int(rgba[base + 2])
            luma[i] = (r * 77 + g * 150 + b * 29) >> 8
            if a > 32 {
                let key = UInt16(((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4))
                buckets.insert(key)
            }
        }

        // Transparent sprites, icons, cutouts, and PNG illustrations
        let transparentRatio = Double(transparentPixels) / Double(totalPixels)
        if loaded.hasAlpha && transparentRatio > 0.015 {
            return ImageClassification(recommendedPreset: .art, reason: "Transparent artwork or graphic")
        }

        var flatCount = 0
        var microTextureCount = 0
        var sharpEdgeCount = 0
        var interiorCount = 0

        if w > 2 && h > 2 {
            for y in 0..<(h - 1) {
                let row = y * w
                let nextRow = (y + 1) * w
                for x in 0..<(w - 1) {
                    let c = luma[row + x]
                    let dx = abs(c - luma[row + x + 1])
                    let dy = abs(c - luma[nextRow + x])
                    let d = max(dx, dy)
                    interiorCount += 1
                    if d <= 3 {
                        flatCount += 1
                    } else if d <= 24 {
                        microTextureCount += 1
                    } else if d >= 38 {
                        sharpEdgeCount += 1
                    }
                }
            }
        }

        let denom = Double(max(interiorCount, 1))
        let flatRatio = Double(flatCount) / denom
        let microRatio = Double(microTextureCount) / denom
        let sharpRatio = Double(sharpEdgeCount) / denom
        let uniqueBuckets = buckets.count

        // Digital art, anime, cel shading, icons, UI graphics:
        // Large flat fills + compact color palette or crisp linework relative to micro-texture
        if flatRatio >= 0.48 && (uniqueBuckets <= 220 || (sharpRatio >= 0.025 && sharpRatio / max(microRatio, 0.01) >= 0.28)) {
            return ImageClassification(recommendedPreset: .art, reason: "Flat color fills and crisp edges")
        }

        // Real photography: continuous micro-texture, natural grain, rich continuous tones
        if microRatio >= 0.40 && flatRatio <= 0.42 {
            return ImageClassification(recommendedPreset: .photo, reason: "Photographic micro-texture")
        }

        if uniqueBuckets >= 260 && flatRatio <= 0.52 {
            return ImageClassification(recommendedPreset: .photo, reason: "Continuous photographic tones")
        }

        return ImageClassification(recommendedPreset: .universal, reason: "Mixed photo and graphic content")
    }

    private static func hasCameraEXIF(_ metadata: [String: Any]) -> Bool {
        if let tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            if tiff[kCGImagePropertyTIFFMake as String] != nil || tiff[kCGImagePropertyTIFFModel as String] != nil {
                return true
            }
        }
        if let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            if exif[kCGImagePropertyExifExposureTime as String] != nil
                || exif[kCGImagePropertyExifFNumber as String] != nil
                || exif[kCGImagePropertyExifISOSpeedRatings as String] != nil
                || exif[kCGImagePropertyExifLensModel as String] != nil
            {
                return true
            }
        }
        return false
    }
}
