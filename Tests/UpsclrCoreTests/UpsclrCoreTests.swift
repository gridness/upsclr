import CoreGraphics
import Foundation
import Testing
@testable import UpsclrCore

@Suite("UpsclrCore Tests")
struct UpsclrCoreTests {
    @Test("Tile plan feather weights partition unity across seams")
    func tileFeatherPartitionOfUnity() {
        let width = 700
        let height = 530
        let tileSize = 256
        let overlap = 24
        let scale = 2
        let plan = TilePlan.make(width: width, height: height, tileSize: tileSize, overlap: overlap)

        #expect(plan.cols == 3)
        #expect(plan.rows == 3)

        let outW = width * scale
        let outH = height * scale
        var accumW = [Float](repeating: 0, count: outW * outH)

        for tile in plan.tiles {
            let validW = tile.validWidth * scale
            let validH = tile.validHeight * scale
            let wx = TileProcessor.makeFeatherAxis(
                length: validW,
                startOverlap: tile.leftOverlap * scale,
                endOverlap: tile.rightOverlap * scale
            )
            let wy = TileProcessor.makeFeatherAxis(
                length: validH,
                startOverlap: tile.topOverlap * scale,
                endOverlap: tile.bottomOverlap * scale
            )
            for oy in 0..<validH {
                for ox in 0..<validW {
                    let gx = tile.originX * scale + ox
                    let gy = tile.originY * scale + oy
                    accumW[gy * outW + gx] += wx[ox] * wy[oy]
                }
            }
        }

        // Every single output pixel must sum cleanly to 1.0 (zero seam brightness shift)
        var maxDeviation: Float = 0
        for w in accumW {
            maxDeviation = max(maxDeviation, abs(w - 1.0))
        }
        #expect(maxDeviation < 1e-4)
    }

    @Test("Reflection padding stays strictly in bounds")
    func reflectionPaddingBounds() {
        #expect(TileProcessor.reflectIndex(0, limit: 1) == 0)
        #expect(TileProcessor.reflectIndex(5, limit: 1) == 0)
        #expect(TileProcessor.reflectIndex(-3, limit: 1) == 0)
        for limit in [2, 7, 100] {
            for idx in -20...(limit + 40) {
                let r = TileProcessor.reflectIndex(idx, limit: limit)
                #expect(r >= 0 && r < limit)
            }
        }
    }

    @Test("Config store round-trips and validates keys")
    func configStoreRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("upsclr-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = ConfigStore(fileURL: tmpDir.appendingPathComponent("config.json"))

        var cfg = store.load()
        #expect(cfg == .default)

        try cfg.set(value: "photo", for: .preset)
        try cfg.set(value: "4", for: .scale)
        try cfg.set(value: "png", for: .format)
        try cfg.set(value: "0.95", for: .quality)
        try cfg.set(value: "256", for: .tileSize)
        try cfg.set(value: "32", for: .tileOverlap)
        try cfg.set(value: "false", for: .preserveMetadata)
        try store.save(cfg)

        let reloaded = store.load()
        #expect(reloaded.preset == .photo)
        #expect(reloaded.scale == 4)
        #expect(reloaded.format == .png)
        #expect(abs(reloaded.quality - 0.95) < 1e-6)
        #expect(reloaded.tileSize == 256)
        #expect(reloaded.tileOverlap == 32)
        #expect(reloaded.preserveMetadata == false)

        #expect(throws: UpsclrError.self) {
            try cfg.set(value: "8", for: .scale)
        }
        #expect(throws: UpsclrError.self) {
            try cfg.set(value: "bogus", for: .preset)
        }

        let reset = try store.reset()
        #expect(reset == .default)
    }

    @Test("TargetSize computes exact dimensions preserving aspect ratio")
    func targetSizeResolution() throws {
        let byWidth = try TargetSize(width: 2000).resolvedDimensions(inputWidth: 1000, inputHeight: 500, fallbackScale: 2)
        #expect(byWidth.width == 2000 && byWidth.height == 1000)

        let byHeight = try TargetSize(height: 1500).resolvedDimensions(inputWidth: 1000, inputHeight: 500, fallbackScale: 2)
        #expect(byHeight.width == 3000 && byHeight.height == 1500)

        let byMaxEdge = try TargetSize(maxEdge: 1200).resolvedDimensions(inputWidth: 600, inputHeight: 300, fallbackScale: 2)
        #expect(byMaxEdge.width == 1200 && byMaxEdge.height == 600)
    }

    @Test("SkillManager installs, checks status, and uninstalls cleanly")
    func skillInstallLifecycle() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("upsclr-skill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let before = SkillManager.status(name: "test", directoryURL: tmpDir)
        #expect(!before.installed)

        let skillURL = try SkillManager.install(toDirectory: tmpDir, force: false)
        #expect(FileManager.default.fileExists(atPath: skillURL.path))

        let after = SkillManager.status(name: "test", directoryURL: tmpDir)
        #expect(after.installed)
        #expect(after.upToDate)

        // Idempotent reinstall without --force succeeds when content matches
        _ = try SkillManager.install(toDirectory: tmpDir, force: false)

        let removed = try SkillManager.uninstall(fromDirectory: tmpDir)
        #expect(removed)
        #expect(!SkillManager.status(name: "test", directoryURL: tmpDir).installed)
    }

    @Test("Alpha-safe extraction bleeds opaque colors into transparent pixels")
    func alphaEdgeBleedingPreventsDarkHalos() throws {
        let w = 16
        let h = 16
        let cs = CGColorSpace(name: CGColorSpace.displayP3)!
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        // Paint center 8x8 solid bright red (255, 40, 20, 255), outer border transparent (0, 0, 0, 0)
        for y in 4..<12 {
            for x in 4..<12 {
                let base = (y * w + x) * 4
                rgba[base] = 255
                rgba[base + 1] = 40
                rgba[base + 2] = 20
                rgba[base + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        let cg = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!

        let planar = try ImageIOHelper.extractPlanarRGBAndAlpha(from: cg, colorSpace: cs)
        #expect(planar.alpha != nil)

        // Immediately outside the opaque square (x=3, y=8) must have bled red RGB > 0.8 instead of black 0.0
        let adjacentIdx = 8 * w + 3
        #expect(planar.rgb[adjacentIdx] > 0.8)
        #expect((planar.alpha?[adjacentIdx] ?? 1.0) < 0.01)
    }

    @Test("ImageClassifier distinguishes camera EXIF photos, textured photos, and flat/transparent art")
    func imageClassifierAutoSelection() {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let u8Info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)

        // 1. Flat-color geometric art (opaque)
        let w = 128, h = 128
        var artBytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let base = (y * w + x) * 4
                let inBox = x > 24 && x < 104 && y > 24 && y < 104
                artBytes[base] = inBox ? 240 : 28
                artBytes[base + 1] = inBox ? 90 : 38
                artBytes[base + 2] = inBox ? 70 : 62
                artBytes[base + 3] = 255
            }
        }
        let artCG = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: cs, bitmapInfo: u8Info, provider: CGDataProvider(data: Data(artBytes) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let artLoaded = LoadedImage(cgImage: artCG, colorSpace: cs, metadata: [:], sourceType: .png, hasAlpha: false, sourceURL: nil)
        #expect(ImageClassifier.classify(artLoaded).recommendedPreset == .art)

        // 2. Camera EXIF photo
        let exifLoaded = LoadedImage(
            cgImage: artCG,
            colorSpace: cs,
            metadata: ["{TIFF}": ["Make": "Apple", "Model": "iPhone 16 Pro"]],
            sourceType: .jpeg,
            hasAlpha: false,
            sourceURL: nil
        )
        #expect(ImageClassifier.classify(exifLoaded).recommendedPreset == .photo)

        // 3. Noisy continuous-tone photo without EXIF
        var photoBytes = [UInt8](repeating: 255, count: w * h * 4)
        var seed: UInt64 = 123456789
        for y in 0..<h {
            for x in 0..<w {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n1 = Int((seed >> 33) % 27) - 13
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n2 = Int((seed >> 33) % 27) - 13
                let base = (y * w + x) * 4
                let r = min(255, max(0, (x * 2) + n1))
                let g = min(255, max(0, (y * 2) + n2))
                let b = min(255, max(0, ((x + y)) + n1 / 2))
                photoBytes[base] = UInt8(r)
                photoBytes[base + 1] = UInt8(g)
                photoBytes[base + 2] = UInt8(b)
                photoBytes[base + 3] = 255
            }
        }
        let photoCG = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: cs, bitmapInfo: u8Info, provider: CGDataProvider(data: Data(photoBytes) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let photoLoaded = LoadedImage(cgImage: photoCG, colorSpace: cs, metadata: [:], sourceType: .jpeg, hasAlpha: false, sourceURL: nil)
        #expect(ImageClassifier.classify(photoLoaded).recommendedPreset == .photo)
    }

    @Test("End-to-end Core ML upscale preserves dimensions, alpha, and color profile")
    func endToEndCoreMLUpscale() async throws {
        let registry = ModelRegistry()
        let models = registry.listModels()
        guard !models.isEmpty else {
            // Models not built yet in this environment
            return
        }

        // Virtualized macOS CI VMs lack Metal/ANE hardware and trap inside Core ML MLProgram runtime.
        // Verify all 5 compiled models resolve cleanly on CI; run full inference on real Apple Silicon hardware.
        if ProcessInfo.processInfo.environment["CI"] != nil {
            #expect(models.count >= 5)
            let resolvedPhoto = try registry.resolveModel(preset: .photo, requestedScale: 4)
            let resolvedArt = try registry.resolveModel(preset: .art, requestedScale: 2)
            #expect(resolvedPhoto.id == "photo-4x")
            #expect(resolvedArt.id == "art-2x")
            return
        }

        // Synthesize a 300x200 Display P3 PNG with smooth gradient, sharp diagonal art edge, and transparent corner
        let w = 300
        let h = 200
        let cs = CGColorSpace(name: CGColorSpace.displayP3)!
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let base = (y * w + x) * 4
                let inCircle = (x - 150) * (x - 150) + (y - 100) * (y - 100) < 70 * 70
                let isTransparentCorner = x < 30 && y < 30
                if isTransparentCorner {
                    rgba[base] = 0
                    rgba[base + 1] = 0
                    rgba[base + 2] = 0
                    rgba[base + 3] = 0
                } else if inCircle {
                    rgba[base] = 240
                    rgba[base + 1] = 80
                    rgba[base + 2] = 50
                    rgba[base + 3] = 255
                } else {
                    rgba[base] = UInt8((x * 255) / max(w - 1, 1))
                    rgba[base + 1] = UInt8((y * 255) / max(h - 1, 1))
                    rgba[base + 2] = 160
                    rgba[base + 3] = 255
                }
            }
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        let cg = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("upsclr-e2e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let inputURL = tmpDir.appendingPathComponent("sample.png")
        try ImageIOHelper.save(cg, to: inputURL, format: .png, quality: 1.0, originalMetadata: [:], preserveMetadata: false)

        let engine = UpscaleEngine(registry: registry)
        let isHeadlessCI = ProcessInfo.processInfo.environment["CI"] != nil
        let testCompute: ComputePreference = isHeadlessCI ? .cpuOnly : .all

        // Test universal 2x (multi-tile: 300 > 256 when forcing tileSize 256!)
        let outUni2x = tmpDir.appendingPathComponent("out_uni2x.png")
        let s1 = try await engine.upscaleFile(
            inputURL: inputURL,
            outputURL: outUni2x,
            overwrite: true,
            options: UpscaleOptions(preset: .universal, scale: 2, tileSize: 256, tileOverlap: 24, compute: testCompute)
        )
        #expect(s1.outputWidth == 600)
        #expect(s1.outputHeight == 400)
        #expect(s1.tiles == 2)
        #expect(s1.outputBytes > 1000)

        let reloaded = try ImageIOHelper.load(from: outUni2x)
        #expect(reloaded.width == 600)
        #expect(reloaded.height == 400)
        #expect(reloaded.hasAlpha)
        #expect(reloaded.colorSpace.name == CGColorSpace.displayP3)

        // Test photo 2x (supersampled from photo-4x + Lanczos downscale)
        let outPhoto2x = tmpDir.appendingPathComponent("out_photo2x.png")
        let s2 = try await engine.upscaleFile(
            inputURL: inputURL,
            outputURL: outPhoto2x,
            overwrite: true,
            options: UpscaleOptions(preset: .photo, scale: 2, compute: testCompute)
        )
        #expect(s2.outputWidth == 600)
        #expect(s2.outputHeight == 400)
        #expect(s2.modelID == "photo-4x")

        // Test art 4x
        let outArt4x = tmpDir.appendingPathComponent("out_art4x.png")
        let s3 = try await engine.upscaleFile(
            inputURL: inputURL,
            outputURL: outArt4x,
            overwrite: true,
            options: UpscaleOptions(preset: .art, scale: 4, compute: testCompute)
        )
        #expect(s3.outputWidth == 1200)
        #expect(s3.outputHeight == 800)
        #expect(s3.modelID == "art-4x")
    }
}
