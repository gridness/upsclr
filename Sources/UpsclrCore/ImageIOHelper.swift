import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct LoadedImage: @unchecked Sendable {
    public let cgImage: CGImage
    public let colorSpace: CGColorSpace
    public let metadata: [String: Any]
    public let sourceType: UTType?
    public let hasAlpha: Bool
    public let sourceURL: URL?

    public var width: Int { cgImage.width }
    public var height: Int { cgImage.height }
}

public struct PlanarImageBuffer: Sendable {
    public let width: Int
    public let height: Int
    /// Planar RGB in [0, 1], layout: R (W*H), G (W*H), B (W*H)
    public let rgb: [Float]
    /// Optional unpremultiplied alpha plane in [0, 1], layout: W*H
    public let alpha: [Float]?
}

public enum ImageIOHelper {
    public static func load(from url: URL) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw UpsclrError.imageLoadFailed(url)
        }
        guard let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw UpsclrError.imageLoadFailed(url)
        }

        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let orientation = (props[kCGImagePropertyOrientation as String] as? Int) ?? 1
        let sourceType = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
        let colorSpace = workingRGBColorSpace(for: rawImage)
        let upright = applyExifOrientation(rawImage, orientation: orientation, colorSpace: colorSpace)
        let hasAlpha = imageHasMeaningfulAlpha(upright)

        return LoadedImage(
            cgImage: upright,
            colorSpace: colorSpace,
            metadata: props,
            sourceType: sourceType,
            hasAlpha: hasAlpha,
            sourceURL: url
        )
    }

    public static func load(cgImage: CGImage, sourceURL: URL? = nil) -> LoadedImage {
        let colorSpace = workingRGBColorSpace(for: cgImage)
        let hasAlpha = imageHasMeaningfulAlpha(cgImage)
        return LoadedImage(
            cgImage: cgImage,
            colorSpace: colorSpace,
            metadata: [:],
            sourceType: .png,
            hasAlpha: hasAlpha,
            sourceURL: sourceURL
        )
    }

    public static func workingRGBColorSpace(for image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    private static func imageHasMeaningfulAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }

    private static func applyExifOrientation(
        _ image: CGImage,
        orientation: Int,
        colorSpace: CGColorSpace
    ) -> CGImage {
        guard orientation >= 2 && orientation <= 8 else { return image }

        let srcW = image.width
        let srcH = image.height
        let swapAxes = orientation >= 5 && orientation <= 8
        let dstW = swapAxes ? srcH : srcW
        let dstH = swapAxes ? srcW : srcH

        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }

        // CoreGraphics coordinates have origin at bottom-left
        var transform = CGAffineTransform.identity
        switch orientation {
        case 2: // Flip horizontal
            transform = CGAffineTransform(translationX: CGFloat(dstW), y: 0).scaledBy(x: -1, y: 1)
        case 3: // Rotate 180
            transform = CGAffineTransform(translationX: CGFloat(dstW), y: CGFloat(dstH)).rotated(by: .pi)
        case 4: // Flip vertical
            transform = CGAffineTransform(translationX: 0, y: CGFloat(dstH)).scaledBy(x: 1, y: -1)
        case 5: // Transpose
            transform = CGAffineTransform(translationX: CGFloat(dstW), y: CGFloat(dstH))
                .rotated(by: -.pi / 2)
                .scaledBy(x: -1, y: 1)
        case 6: // Rotate 90 CW
            transform = CGAffineTransform(translationX: 0, y: CGFloat(dstH)).rotated(by: -.pi / 2)
        case 7: // Transverse
            transform = CGAffineTransform(translationX: 0, y: 0)
                .rotated(by: .pi / 2)
                .scaledBy(x: -1, y: 1)
        case 8: // Rotate 90 CCW
            transform = CGAffineTransform(translationX: CGFloat(dstW), y: 0).rotated(by: .pi / 2)
        default:
            break
        }

        ctx.concatenate(transform)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return ctx.makeImage() ?? image
    }

    public static func extractPlanarRGBAndAlpha(
        from image: CGImage,
        colorSpace: CGColorSpace
    ) throws -> PlanarImageBuffer {
        let width = image.width
        let height = image.height
        let pixelCount = width * height

        // Render into Float32 premultiplied RGBA to preserve precision (including 16-bit PNGs / P3)
        var rgba = [Float](repeating: 0, count: pixelCount * 4)
        #if _endian(little)
        let host32Order = CGBitmapInfo.byteOrder32Little.rawValue
        #else
        let host32Order = CGBitmapInfo.byteOrder32Big.rawValue
        #endif
        let floatBitmapInfo = CGBitmapInfo.floatComponents.rawValue
            | host32Order
            | CGImageAlphaInfo.premultipliedLast.rawValue

        var rendered = false
        rgba.withUnsafeMutableBytes { rawBuf in
            if let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 32,
                bytesPerRow: width * 16,
                space: colorSpace,
                bitmapInfo: floatBitmapInfo
            ) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                rendered = true
            }
        }

        if !rendered {
            // Fallback to 8-bit RGBA in sRGB if an exotic ICC profile rejects 32-bit float contexts
            var bytes = [UInt8](repeating: 0, count: pixelCount * 4)
            let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
            let u8Info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let ok = bytes.withUnsafeMutableBytes { rawBuf -> Bool in
                guard let ctx = CGContext(
                    data: rawBuf.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: srgb,
                    bitmapInfo: u8Info
                ) else {
                    return false
                }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard ok else {
                throw UpsclrError.coreMLError("Failed to rasterize input image into RGB buffer.")
            }
            let scale: Float = 1.0 / 255.0
            for i in 0..<(pixelCount * 4) {
                rgba[i] = Float(bytes[i]) * scale
            }
        }

        var rgb = [Float](repeating: 0, count: pixelCount * 3)
        var alpha = [Float](repeating: 1, count: pixelCount)
        var anyTransparent = false

        let gOffset = pixelCount
        let bOffset = pixelCount * 2

        for i in 0..<pixelCount {
            let base = i * 4
            let a = min(max(rgba[base + 3], 0.0), 1.0)
            alpha[i] = a
            if a < 0.999 {
                anyTransparent = true
            }
            if a > 1e-4 {
                let invA = 1.0 / a
                rgb[i] = min(max(rgba[base] * invA, 0.0), 1.0)
                rgb[gOffset + i] = min(max(rgba[base + 1] * invA, 0.0), 1.0)
                rgb[bOffset + i] = min(max(rgba[base + 2] * invA, 0.0), 1.0)
            } else {
                rgb[i] = 0
                rgb[gOffset + i] = 0
                rgb[bOffset + i] = 0
            }
        }

        if anyTransparent {
            bleedTransparentEdges(rgb: &rgb, alpha: alpha, width: width, height: height, iterations: 8)
            return PlanarImageBuffer(width: width, height: height, rgb: rgb, alpha: alpha)
        } else {
            return PlanarImageBuffer(width: width, height: height, rgb: rgb, alpha: nil)
        }
    }

    /// Dilates opaque RGB colors into fully-transparent neighbors so neural convolutions
    /// near transparent boundaries never pull black (0,0,0) into edge halos.
    private static func bleedTransparentEdges(
        rgb: inout [Float],
        alpha: [Float],
        width: Int,
        height: Int,
        iterations: Int
    ) {
        let count = width * height
        var valid = [Bool](repeating: false, count: count)
        var hasInvalid = false
        var hasValid = false
        for i in 0..<count {
            if alpha[i] > 1e-4 {
                valid[i] = true
                hasValid = true
            } else {
                hasInvalid = true
            }
        }
        guard hasValid && hasInvalid else { return }

        let gOff = count
        let bOff = count * 2
        let dx = [-1, 1, 0, 0, -1, 1, -1, 1]
        let dy = [0, 0, -1, 1, -1, -1, 1, 1]

        for _ in 0..<iterations {
            var nextValid = valid
            var updatedIndices: [Int] = []
            var updatedR: [Float] = []
            var updatedG: [Float] = []
            var updatedB: [Float] = []

            for y in 0..<height {
                for x in 0..<width {
                    let idx = y * width + x
                    if valid[idx] { continue }
                    var sumR: Float = 0
                    var sumG: Float = 0
                    var sumB: Float = 0
                    var nCount: Float = 0
                    for k in 0..<8 {
                        let nx = x + dx[k]
                        let ny = y + dy[k]
                        if nx >= 0, nx < width, ny >= 0, ny < height {
                            let nIdx = ny * width + nx
                            if valid[nIdx] {
                                sumR += rgb[nIdx]
                                sumG += rgb[gOff + nIdx]
                                sumB += rgb[bOff + nIdx]
                                nCount += 1
                            }
                        }
                    }
                    if nCount > 0 {
                        let inv = 1.0 / nCount
                        updatedIndices.append(idx)
                        updatedR.append(sumR * inv)
                        updatedG.append(sumG * inv)
                        updatedB.append(sumB * inv)
                        nextValid[idx] = true
                    }
                }
            }

            if updatedIndices.isEmpty { break }
            for i in 0..<updatedIndices.count {
                let idx = updatedIndices[i]
                rgb[idx] = updatedR[i]
                rgb[gOff + idx] = updatedG[i]
                rgb[bOff + idx] = updatedB[i]
            }
            valid = nextValid
        }
    }

    public static func upscaleAlpha(
        _ alpha: [Float],
        srcWidth: Int,
        srcHeight: Int,
        dstWidth: Int,
        dstHeight: Int
    ) -> [Float] {
        var src = alpha
        var dst = [Float](repeating: 1.0, count: dstWidth * dstHeight)

        let err: vImage_Error = src.withUnsafeMutableBufferPointer { srcBuf in
            dst.withUnsafeMutableBufferPointer { dstBuf in
                var srcV = vImage_Buffer(
                    data: srcBuf.baseAddress,
                    height: vImagePixelCount(srcHeight),
                    width: vImagePixelCount(srcWidth),
                    rowBytes: srcWidth * MemoryLayout<Float>.stride
                )
                var dstV = vImage_Buffer(
                    data: dstBuf.baseAddress,
                    height: vImagePixelCount(dstHeight),
                    width: vImagePixelCount(dstWidth),
                    rowBytes: dstWidth * MemoryLayout<Float>.stride
                )
                return vImageScale_PlanarF(&srcV, &dstV, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }

        if err != kvImageNoError {
            // Simple bilinear fallback
            for y in 0..<dstHeight {
                let sy = (Float(y) + 0.5) * Float(srcHeight) / Float(dstHeight) - 0.5
                let y0 = max(0, min(srcHeight - 1, Int(floor(sy))))
                let y1 = max(0, min(srcHeight - 1, y0 + 1))
                let fy = sy - Float(y0)
                for x in 0..<dstWidth {
                    let sx = (Float(x) + 0.5) * Float(srcWidth) / Float(dstWidth) - 0.5
                    let x0 = max(0, min(srcWidth - 1, Int(floor(sx))))
                    let x1 = max(0, min(srcWidth - 1, x0 + 1))
                    let fx = sx - Float(x0)
                    let a00 = alpha[y0 * srcWidth + x0]
                    let a10 = alpha[y0 * srcWidth + x1]
                    let a01 = alpha[y1 * srcWidth + x0]
                    let a11 = alpha[y1 * srcWidth + x1]
                    let top = a00 + (a10 - a00) * fx
                    let bot = a01 + (a11 - a01) * fx
                    dst[y * dstWidth + x] = top + (bot - top) * fy
                }
            }
        }

        // Clamp Lanczos ringing into [0, 1]
        for i in 0..<dst.count {
            let v = dst[i]
            if v < 0 { dst[i] = 0 } else if v > 1 { dst[i] = 1 }
        }
        return dst
    }

    public static func makeCGImage(
        planarRGB: [Float],
        width: Int,
        height: Int,
        alpha: [Float]?,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        let count = width * height
        let gOff = count
        let bOff = count * 2
        var rgba = [UInt8](repeating: 255, count: count * 4)

        if let alpha {
            for i in 0..<count {
                let a = min(max(alpha[i], 0.0), 1.0)
                let r = min(max(planarRGB[i], 0.0), 1.0) * a
                let g = min(max(planarRGB[gOff + i], 0.0), 1.0) * a
                let b = min(max(planarRGB[bOff + i], 0.0), 1.0) * a
                let base = i * 4
                rgba[base] = UInt8(r * 255.0 + 0.5)
                rgba[base + 1] = UInt8(g * 255.0 + 0.5)
                rgba[base + 2] = UInt8(b * 255.0 + 0.5)
                rgba[base + 3] = UInt8(a * 255.0 + 0.5)
            }
        } else {
            for i in 0..<count {
                let r = min(max(planarRGB[i], 0.0), 1.0)
                let g = min(max(planarRGB[gOff + i], 0.0), 1.0)
                let b = min(max(planarRGB[bOff + i], 0.0), 1.0)
                let base = i * 4
                rgba[base] = UInt8(r * 255.0 + 0.5)
                rgba[base + 1] = UInt8(g * 255.0 + 0.5)
                rgba[base + 2] = UInt8(b * 255.0 + 0.5)
                rgba[base + 3] = 255
            }
        }

        let alphaInfo: CGImageAlphaInfo = alpha != nil ? .premultipliedLast : .noneSkipLast
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | alphaInfo.rawValue)
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              )
        else {
            throw UpsclrError.coreMLError("Failed to construct output CGImage.")
        }
        return cgImage
    }

    public static func resizeLanczos(
        _ image: CGImage,
        targetWidth: Int,
        targetHeight: Int,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        if image.width == targetWidth && image.height == targetHeight {
            return image
        }

        let srcW = image.width
        let srcH = image.height
        let hasAlpha = imageHasMeaningfulAlpha(image)
        let alphaInfo: CGImageAlphaInfo = hasAlpha ? .premultipliedLast : .noneSkipLast
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | alphaInfo.rawValue

        var srcBytes = [UInt8](repeating: 0, count: srcW * srcH * 4)
        let drew = srcBytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: srcW,
                height: srcH,
                bitsPerComponent: 8,
                bytesPerRow: srcW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            return true
        }
        guard drew else {
            throw UpsclrError.coreMLError("Failed to rasterize image for Lanczos resize.")
        }

        var dstBytes = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)
        let err: vImage_Error = srcBytes.withUnsafeMutableBytes { srcBuf in
            dstBytes.withUnsafeMutableBytes { dstBuf in
                var srcV = vImage_Buffer(
                    data: srcBuf.baseAddress,
                    height: vImagePixelCount(srcH),
                    width: vImagePixelCount(srcW),
                    rowBytes: srcW * 4
                )
                var dstV = vImage_Buffer(
                    data: dstBuf.baseAddress,
                    height: vImagePixelCount(targetHeight),
                    width: vImagePixelCount(targetWidth),
                    rowBytes: targetWidth * 4
                )
                return vImageScale_ARGB8888(&srcV, &dstV, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        guard err == kvImageNoError else {
            throw UpsclrError.coreMLError("vImage Lanczos resize failed with code \(err).")
        }

        let outData = Data(dstBytes)
        guard let provider = CGDataProvider(data: outData as CFData),
              let outImage = CGImage(
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: targetWidth * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              )
        else {
            throw UpsclrError.coreMLError("Failed to build resized CGImage.")
        }
        return outImage
    }

    public static func save(
        _ image: CGImage,
        to url: URL,
        format: OutputFormat,
        quality: Double,
        originalMetadata: [String: Any],
        preserveMetadata: Bool
    ) throws {
        let resolvedFormat = format.resolved(forInputType: nil, hasAlpha: imageHasMeaningfulAlpha(image))
        let utType = resolvedFormat.utType ?? .png

        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            throw UpsclrError.imageSaveFailed(url, "Could not create image destination for \(utType.identifier).")
        }

        var options: [String: Any] = [:]
        if preserveMetadata {
            for key in [
                kCGImagePropertyExifDictionary as String,
                kCGImagePropertyIPTCDictionary as String,
                kCGImagePropertyGPSDictionary as String,
                kCGImagePropertyTIFFDictionary as String,
            ] {
                if var dict = originalMetadata[key] as? [String: Any] {
                    if key == (kCGImagePropertyTIFFDictionary as String) {
                        dict.removeValue(forKey: kCGImagePropertyTIFFOrientation as String)
                    }
                    if key == (kCGImagePropertyExifDictionary as String) {
                        dict[kCGImagePropertyExifPixelXDimension as String] = image.width
                        dict[kCGImagePropertyExifPixelYDimension as String] = image.height
                    }
                    options[key] = dict
                }
            }
        }
        options[kCGImagePropertyOrientation as String] = 1
        options[kCGImagePropertyPixelWidth as String] = image.width
        options[kCGImagePropertyPixelHeight as String] = image.height

        if resolvedFormat.supportsLossyQuality {
            options[kCGImageDestinationLossyCompressionQuality as String] = min(max(quality, 0.1), 1.0)
        }

        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw UpsclrError.imageSaveFailed(url, "CGImageDestinationFinalize returned false.")
        }
    }
}
