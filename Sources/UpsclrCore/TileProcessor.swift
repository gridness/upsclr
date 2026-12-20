import CoreML
import Foundation

public struct TileRect: Equatable, Sendable {
    public let col: Int
    public let row: Int
    public let originX: Int
    public let originY: Int
    public let validWidth: Int
    public let validHeight: Int
    public let leftOverlap: Int
    public let rightOverlap: Int
    public let topOverlap: Int
    public let bottomOverlap: Int
}

public struct TilePlan: Sendable {
    public let imageWidth: Int
    public let imageHeight: Int
    public let tileSize: Int
    public let overlap: Int
    public let cols: Int
    public let rows: Int
    public let tiles: [TileRect]

    public static func make(
        width: Int,
        height: Int,
        tileSize: Int,
        overlap: Int
    ) -> TilePlan {
        let clampedOverlap = max(0, min(overlap, tileSize / 3))
        let xOrigins = computeAxisOrigins(length: width, tileSize: tileSize, overlap: clampedOverlap)
        let yOrigins = computeAxisOrigins(length: height, tileSize: tileSize, overlap: clampedOverlap)

        var tiles: [TileRect] = []
        tiles.reserveCapacity(xOrigins.count * yOrigins.count)

        for (r, oy) in yOrigins.enumerated() {
            let validH = min(tileSize, height - oy)
            let topOv = r > 0 ? max(0, yOrigins[r - 1] + tileSize - oy) : 0
            let botOv = r + 1 < yOrigins.count ? max(0, oy + tileSize - yOrigins[r + 1]) : 0

            for (c, ox) in xOrigins.enumerated() {
                let validW = min(tileSize, width - ox)
                let leftOv = c > 0 ? max(0, xOrigins[c - 1] + tileSize - ox) : 0
                let rightOv = c + 1 < xOrigins.count ? max(0, ox + tileSize - xOrigins[c + 1]) : 0

                tiles.append(TileRect(
                    col: c,
                    row: r,
                    originX: ox,
                    originY: oy,
                    validWidth: validW,
                    validHeight: validH,
                    leftOverlap: leftOv,
                    rightOverlap: rightOv,
                    topOverlap: topOv,
                    bottomOverlap: botOv
                ))
            }
        }

        return TilePlan(
            imageWidth: width,
            imageHeight: height,
            tileSize: tileSize,
            overlap: clampedOverlap,
            cols: xOrigins.count,
            rows: yOrigins.count,
            tiles: tiles
        )
    }

    private static func computeAxisOrigins(length: Int, tileSize: Int, overlap: Int) -> [Int] {
        guard length > tileSize else { return [0] }
        let stride = max(1, tileSize - overlap)
        var origins: [Int] = []
        var pos = 0
        while pos + tileSize < length {
            origins.append(pos)
            pos += stride
        }
        let last = length - tileSize
        if origins.last != last {
            origins.append(last)
        }
        return origins
    }
}

public enum TileProcessor {
    @inline(__always)
    public static func reflectIndex(_ index: Int, limit: Int) -> Int {
        guard limit > 1 else { return 0 }
        var i = index
        while i < 0 || i >= limit {
            if i < 0 {
                i = -i
            }
            if i >= limit {
                i = 2 * limit - 2 - i
            }
        }
        return i
    }

    public static func makeFeatherAxis(length: Int, startOverlap: Int, endOverlap: Int) -> [Float] {
        var weights = [Float](repeating: 1.0, count: length)
        if startOverlap > 0 {
            let count = min(startOverlap, length)
            let denom = Float(startOverlap)
            for i in 0..<count {
                let t = (Float(i) + 0.5) / denom
                weights[i] *= 0.5 - 0.5 * cosf(.pi * t)
            }
        }
        if endOverlap > 0 {
            let count = min(endOverlap, length)
            let denom = Float(endOverlap)
            for i in 0..<count {
                let t = (Float(i) + 0.5) / denom
                let idx = length - 1 - i
                weights[idx] *= 0.5 - 0.5 * cosf(.pi * t)
            }
        }
        return weights
    }

    public static func upscalePlanarRGB(
        inputRGB: [Float],
        width: Int,
        height: Int,
        model: MLModel,
        scale: Int,
        tileSize: Int,
        overlap: Int,
        onTileComplete: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> (rgb: [Float], outWidth: Int, outHeight: Int, tileCount: Int) {
        let plan = TilePlan.make(width: width, height: height, tileSize: tileSize, overlap: overlap)
        let outW = width * scale
        let outH = height * scale
        let outPixels = outW * outH

        var accumRGB = [Float](repeating: 0, count: outPixels * 3)
        var accumW = [Float](repeating: 0, count: outPixels)

        let inPixels = width * height
        let inGOff = inPixels
        let inBOff = inPixels * 2

        let outGOff = outPixels
        let outBOff = outPixels * 2

        let tileArea = tileSize * tileSize
        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "input"
        let outputName = model.modelDescription.outputDescriptionsByName.keys.first ?? "output"

        let inputArray = try MLMultiArray(
            shape: [1, 3, NSNumber(value: tileSize), NSNumber(value: tileSize)],
            dataType: .float32
        )
        let inPtr = inputArray.dataPointer.assumingMemoryBound(to: Float.self)

        for (index, tile) in plan.tiles.enumerated() {
            try Task.checkCancellation()

            // Populate input tile with reflection padding at outer boundaries
            for ty in 0..<tileSize {
                let sy = reflectIndex(tile.originY + ty, limit: height)
                let srcRowOff = sy * width
                let dstRowOff = ty * tileSize
                for tx in 0..<tileSize {
                    let sx = reflectIndex(tile.originX + tx, limit: width)
                    let srcIdx = srcRowOff + sx
                    let dstIdx = dstRowOff + tx
                    inPtr[dstIdx] = inputRGB[srcIdx]
                    inPtr[tileArea + dstIdx] = inputRGB[inGOff + srcIdx]
                    inPtr[tileArea * 2 + dstIdx] = inputRGB[inBOff + srcIdx]
                }
            }

            let provider = try MLDictionaryFeatureProvider(dictionary: [
                inputName: MLFeatureValue(multiArray: inputArray),
            ])
            let prediction = try model.prediction(from: provider)

            guard let outputArray = prediction.featureValue(for: outputName)?.multiArrayValue else {
                throw UpsclrError.coreMLError("Model output '\(outputName)' missing or not an MLMultiArray.")
            }

            let outTileSize = tileSize * scale
            let outTileArea = outTileSize * outTileSize
            let validOutW = tile.validWidth * scale
            let validOutH = tile.validHeight * scale
            let dstOriginX = tile.originX * scale
            let dstOriginY = tile.originY * scale

            let wx = makeFeatherAxis(
                length: validOutW,
                startOverlap: tile.leftOverlap * scale,
                endOverlap: tile.rightOverlap * scale
            )
            let wy = makeFeatherAxis(
                length: validOutH,
                startOverlap: tile.topOverlap * scale,
                endOverlap: tile.bottomOverlap * scale
            )

            switch outputArray.dataType {
            case .float32:
                let outPtr = outputArray.dataPointer.assumingMemoryBound(to: Float.self)
                for oy in 0..<validOutH {
                    let weightY = wy[oy]
                    let srcRow = oy * outTileSize
                    let dstRow = (dstOriginY + oy) * outW + dstOriginX
                    for ox in 0..<validOutW {
                        let w = weightY * wx[ox]
                        let sIdx = srcRow + ox
                        let dIdx = dstRow + ox
                        accumRGB[dIdx] += outPtr[sIdx] * w
                        accumRGB[outGOff + dIdx] += outPtr[outTileArea + sIdx] * w
                        accumRGB[outBOff + dIdx] += outPtr[outTileArea * 2 + sIdx] * w
                        accumW[dIdx] += w
                    }
                }
            case .float16:
                let outPtr = outputArray.dataPointer.assumingMemoryBound(to: Float16.self)
                for oy in 0..<validOutH {
                    let weightY = wy[oy]
                    let srcRow = oy * outTileSize
                    let dstRow = (dstOriginY + oy) * outW + dstOriginX
                    for ox in 0..<validOutW {
                        let w = weightY * wx[ox]
                        let sIdx = srcRow + ox
                        let dIdx = dstRow + ox
                        accumRGB[dIdx] += Float(outPtr[sIdx]) * w
                        accumRGB[outGOff + dIdx] += Float(outPtr[outTileArea + sIdx]) * w
                        accumRGB[outBOff + dIdx] += Float(outPtr[outTileArea * 2 + sIdx]) * w
                        accumW[dIdx] += w
                    }
                }
            default:
                throw UpsclrError.coreMLError("Unsupported output MLMultiArray data type: \(outputArray.dataType.rawValue)")
            }

            onTileComplete?(index + 1, plan.tiles.count)
        }

        // Normalize accumulated channels and clamp into [0, 1]
        for i in 0..<outPixels {
            let invW = 1.0 / max(accumW[i], 1e-6)
            accumRGB[i] = min(max(accumRGB[i] * invW, 0.0), 1.0)
            accumRGB[outGOff + i] = min(max(accumRGB[outGOff + i] * invW, 0.0), 1.0)
            accumRGB[outBOff + i] = min(max(accumRGB[outBOff + i] * invW, 0.0), 1.0)
        }

        return (accumRGB, outW, outH, plan.tiles.count)
    }
}
