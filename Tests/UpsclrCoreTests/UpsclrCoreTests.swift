import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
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
        try cfg.set(value: "coreml", for: .videoEngine)
        try cfg.set(value: "prores", for: .videoCodec)
        try cfg.set(value: "60", for: .videoFPS)
        try store.save(cfg)

        let reloaded = store.load()
        #expect(reloaded.preset == .photo)
        #expect(reloaded.scale == 4)
        #expect(reloaded.format == .png)
        #expect(abs(reloaded.quality - 0.95) < 1e-6)
        #expect(reloaded.tileSize == 256)
        #expect(reloaded.tileOverlap == 32)
        #expect(reloaded.preserveMetadata == false)
        #expect(reloaded.videoEngine == .coreml)
        #expect(reloaded.videoCodec == .prores)
        #expect(reloaded.videoFPS == .fixed(60))

        #expect(throws: UpsclrError.self) {
            try cfg.set(value: "8", for: .scale)
        }
        #expect(throws: UpsclrError.self) {
            try cfg.set(value: "bogus", for: .preset)
        }
        #expect(throws: UpsclrError.self) {
            try cfg.set(value: "999", for: .videoFPS)
        }

        // Verify backward-compatible decoding of v1.0.0 config.json missing video keys
        let legacyJSON = """
        {
          "compute": "all",
          "format": "png",
          "outputSuffix": "_up",
          "preserveMetadata": true,
          "preset": "art",
          "quality": 0.9,
          "scale": 4,
          "tileOverlap": 24
        }
        """
        try legacyJSON.write(to: store.fileURL, atomically: true, encoding: .utf8)
        let fromLegacy = store.load()
        #expect(fromLegacy.preset == .art)
        #expect(fromLegacy.scale == 4)
        #expect(fromLegacy.videoEngine == .auto)
        #expect(fromLegacy.videoCodec == .hevc)
        #expect(fromLegacy.videoFPS == .source)

        let reset = try store.reset()
        #expect(reset == .default)
    }

    @Test("FrameRateTarget parses multipliers, fixed rates, and source")
    func frameRateTargetParsing() {
        #expect(FrameRateTarget(parsing: "source") == .source)
        #expect(FrameRateTarget(parsing: "off") == .source)
        #expect(FrameRateTarget(parsing: "1x") == .source)
        #expect(FrameRateTarget(parsing: "2x") == .multiplier(2))
        #expect(FrameRateTarget(parsing: "4x") == .multiplier(4))
        #expect(FrameRateTarget(parsing: "60") == .fixed(60))
        #expect(FrameRateTarget(parsing: "120fps") == .fixed(120))
        #expect(FrameRateTarget(parsing: "bogus") == nil)

        #expect(abs(FrameRateTarget.multiplier(2).resolvedTargetFPS(sourceFPS: 24) - 48) < 0.01)
        #expect(abs(FrameRateTarget.fixed(60).resolvedTargetFPS(sourceFPS: 24) - 60) < 0.01)
        #expect(!FrameRateTarget.source.requiresInterpolation(sourceFPS: 30))
        #expect(FrameRateTarget.multiplier(2).requiresInterpolation(sourceFPS: 30))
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

        // Test photo 2x and 4x on 512px tile (regression test for RealPLKSR slice_update GPU black-image bug!)
        let outPhoto2x = tmpDir.appendingPathComponent("out_photo2x.png")
        let s2 = try await engine.upscaleFile(
            inputURL: inputURL,
            outputURL: outPhoto2x,
            overwrite: true,
            options: UpscaleOptions(preset: .photo, scale: 2, tileSize: 512, compute: testCompute)
        )
        #expect(s2.outputWidth == 600)
        #expect(s2.outputHeight == 400)
        #expect(s2.modelID == "photo-4x")
        let photo2xStats = try meanAndStdRGB(of: outPhoto2x)
        #expect(photo2xStats.mean > 0.25, "photo-4x 2x output must not be black (mean=\(photo2xStats.mean))")
        #expect(photo2xStats.std > 0.10, "photo-4x 2x output must preserve contrast (std=\(photo2xStats.std))")

        let outPhoto4x = tmpDir.appendingPathComponent("out_photo4x.png")
        let s2b = try await engine.upscaleFile(
            inputURL: inputURL,
            outputURL: outPhoto4x,
            overwrite: true,
            options: UpscaleOptions(preset: .photo, scale: 4, tileSize: 512, compute: .cpuAndGPU)
        )
        #expect(s2b.outputWidth == 1200)
        #expect(s2b.outputHeight == 800)
        let photo4xStats = try meanAndStdRGB(of: outPhoto4x)
        #expect(photo4xStats.mean > 0.25, "photo-4x 4x GPU 512px tile output must not be black (mean=\(photo4xStats.mean))")
        #expect(photo4xStats.std > 0.10, "photo-4x 4x GPU 512px tile output must preserve contrast (std=\(photo4xStats.std))")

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

    @Test("End-to-end video upscaling (Apple SR + Core ML) and VideoToolbox frame generation")
    func endToEndVideoUpscaleAndFrameGen() async throws {
        // Virtualized macOS CI VMs lack Metal/ANE/VideoToolbox hardware encoders/ML processors.
        if ProcessInfo.processInfo.environment["CI"] != nil {
            _ = VideoCapabilities.status()
            return
        }

        let registry = ModelRegistry()
        guard !registry.listModels().isEmpty else { return }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("upsclr-vid-e2e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let inputVideo = tmpDir.appendingPathComponent("clip.mp4")
        try await synthesizeTestVideo(to: inputVideo, width: 320, height: 180, fps: 24, frameCount: 16, includeAudio: true)

        let probe = try await VideoProbe.inspect(url: inputVideo)
        #expect(probe.width == 320)
        #expect(probe.height == 180)
        #expect(probe.hasAudio)
        #expect(probe.previewImage != nil)

        let videoEngine = VideoUpscaleEngine(registry: registry)

        // 1. Core ML 2x upscale + VideoToolbox 2x frame generation (24 -> 48 fps)
        let outCoreML = tmpDir.appendingPathComponent("clip_coreml_2x_48fps.mp4")
        let s1 = try await videoEngine.upscaleVideo(
            inputURL: inputVideo,
            outputURL: outCoreML,
            overwrite: true,
            options: VideoUpscaleOptions(
                preset: .art,
                scale: 2,
                engine: .coreml,
                frameRateTarget: .multiplier(2),
                codec: .hevc,
                quality: 0.9,
                preserveAudio: true
            )
        )
        #expect(s1.engineUsed == "coreml")
        #expect(s1.outputWidth == 640)
        #expect(s1.outputHeight == 360)
        #expect(s1.frameGenUsed)
        #expect(s1.outputFrames >= 26)
        #expect(s1.audioPreserved)
        #expect(s1.outputBytes > 5000)

        let outProbe1 = try await VideoProbe.inspect(url: outCoreML)
        #expect(outProbe1.width == 640)
        #expect(outProbe1.height == 360)
        #expect(outProbe1.hasAudio)
        if let frameCG = outProbe1.previewImage {
            let stats = try meanAndStdRGB(cgImage: frameCG)
            #expect(stats.mean > 0.15, "Upscaled video frame must not be black")
            #expect(stats.std > 0.08, "Upscaled video frame must preserve color contrast")
        }

        // 2. Frame generation only (scale 1x, 24 -> 60 fps)
        let outFGOnly = tmpDir.appendingPathComponent("clip_60fps.mp4")
        let s2 = try await videoEngine.upscaleVideo(
            inputURL: inputVideo,
            outputURL: outFGOnly,
            overwrite: true,
            options: VideoUpscaleOptions(
                preset: .auto,
                scale: 1,
                engine: .auto,
                frameRateTarget: .fixed(60),
                codec: .hevc,
                preserveAudio: true
            )
        )
        #expect(s2.engineUsed == "passthrough")
        #expect(s2.outputWidth == 320)
        #expect(s2.outputHeight == 180)
        #expect(s2.frameGenUsed)
        #expect(s2.outputFrames >= 34)
        #expect(s2.audioPreserved)

        // 3. Apple Temporal SR 2x (4x native -> 2x Lanczos) + 2x frame gen when model is ready on macOS 26+
        let caps = VideoCapabilities.status()
        if caps.appleSuperResolutionSupported && caps.appleSuperResolutionModelState == .ready {
            let outApple = tmpDir.appendingPathComponent("clip_apple_2x_48fps.mp4")
            let s3 = try await videoEngine.upscaleVideo(
                inputURL: inputVideo,
                outputURL: outApple,
                overwrite: true,
                options: VideoUpscaleOptions(
                    preset: .photo,
                    scale: 2,
                    engine: .apple,
                    frameRateTarget: .multiplier(2),
                    codec: .hevc,
                    preserveAudio: true
                )
            )
            #expect(s3.engineUsed == "apple-vt-sr")
            #expect(s3.outputWidth == 640)
            #expect(s3.outputHeight == 360)
            #expect(s3.frameGenUsed)
            #expect(s3.outputFrames >= 26)
            #expect(s3.audioPreserved)

            let outProbe3 = try await VideoProbe.inspect(url: outApple)
            if let frameCG = outProbe3.previewImage {
                let stats = try meanAndStdRGB(cgImage: frameCG)
                #expect(stats.mean > 0.15, "Apple SR video frame must not be black")
                #expect(stats.std > 0.08, "Apple SR video frame must preserve color contrast")
            }
        }

        // 4. Single-frame video preview
        let preview = try await videoEngine.previewFrame(
            inputURL: inputVideo,
            atSeconds: 0.25,
            options: VideoUpscaleOptions(preset: .universal, scale: 2, engine: .coreml)
        )
        #expect(preview.upscaled.width == 640)
        #expect(preview.upscaled.height == 360)
        let previewStats = try meanAndStdRGB(cgImage: preview.upscaled)
        #expect(previewStats.mean > 0.15)
    }

    // MARK: - Test Helpers

    private func meanAndStdRGB(of url: URL) throws -> (mean: Double, std: Double) {
        let loaded = try ImageIOHelper.load(from: url)
        return try meanAndStdRGB(cgImage: loaded.cgImage)
    }

    private func meanAndStdRGB(cgImage: CGImage) throws -> (mean: Double, std: Double) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let planar = try ImageIOHelper.extractPlanarRGBAndAlpha(from: cgImage, colorSpace: cs)
        let n = Double(max(planar.rgb.count, 1))
        var sum: Double = 0
        for v in planar.rgb { sum += Double(v) }
        let mean = sum / n
        var sq: Double = 0
        for v in planar.rgb {
            let d = Double(v) - mean
            sq += d * d
        }
        return (mean, sqrt(sq / n))
    }

    private func synthesizeTestVideo(
        to url: URL,
        width: Int,
        height: Int,
        fps: Int32,
        frameCount: Int,
        includeAudio: Bool
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoIn,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(videoIn)

        var audioIn: AVAssetWriterInput?
        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64000,
            ]
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            writer.add(aIn)
            audioIn = aIn
        }

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        for idx in 0..<frameCount {
            while !videoIn.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buf = pb!
            CVPixelBufferLockBaseAddress(buf, [])
            if let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(buf),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                space: cs,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            ) {
                // Smooth sky gradient + moving bright orange circle
                ctx.setFillColor(red: 0.22, green: 0.36, blue: 0.58, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                ctx.setFillColor(red: 0.16, green: 0.48, blue: 0.28, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 3))
                let cx = CGFloat(40 + idx * 14)
                let cy = CGFloat(height / 2) + sin(CGFloat(idx) * 0.4) * 24
                ctx.setFillColor(red: 0.96, green: 0.48, blue: 0.20, alpha: 1.0)
                ctx.fillEllipse(in: CGRect(x: cx - 24, y: cy - 24, width: 48, height: 48))
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(idx), timescale: fps))
        }
        videoIn.markAsFinished()

        if let audioIn {
            let sampleRate: Double = 44100
            let totalSamples = Int((Double(frameCount) / Double(fps)) * sampleRate)
            var asbd = AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 2,
                mFramesPerPacket: 1,
                mBytesPerFrame: 2,
                mChannelsPerFrame: 1,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            var formatDesc: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDesc)

            let chunk = 1024
            var offset = 0
            while offset < totalSamples {
                while !audioIn.isReadyForMoreMediaData {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let count = min(chunk, totalSamples - offset)
                var pcm = [Int16](repeating: 0, count: count)
                for i in 0..<count {
                    let t = Double(offset + i) / sampleRate
                    pcm[i] = Int16(sin(2.0 * .pi * 440.0 * t) * 8000.0)
                }
                let byteLen = count * 2
                var blockBuf: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: nil, memoryBlock: nil, blockLength: byteLen,
                    blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                    dataLength: byteLen, flags: 0, blockBufferOut: &blockBuf
                )
                pcm.withUnsafeBytes { raw in
                    _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: blockBuf!, offsetIntoDestination: 0, dataLength: byteLen)
                }
                var timing = CMSampleTimingInfo(
                    duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
                    presentationTimeStamp: CMTime(value: CMTimeValue(offset), timescale: CMTimeScale(sampleRate)),
                    decodeTimeStamp: .invalid
                )
                var sampleBuf: CMSampleBuffer?
                CMSampleBufferCreate(
                    allocator: nil, dataBuffer: blockBuf, dataReady: true,
                    makeDataReadyCallback: nil, refcon: nil, formatDescription: formatDesc,
                    sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                    sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sampleBuf
                )
                if let sampleBuf {
                    audioIn.append(sampleBuf)
                }
                offset += count
            }
            audioIn.markAsFinished()
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw UpsclrError.videoError("Failed to synthesize test video: \(writer.error?.localizedDescription ?? "unknown")")
        }
    }

    @Test("QuickActionManager installs, validates plists/icons, and uninstalls Finder workflows")
    func quickActionInstallLifecycle() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("upsclr-qa-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fakeApp = URL(fileURLWithPath: "/Applications/Upsclr.app")

        let before = QuickActionManager.allStatuses(in: tmpDir, appBundleURL: fakeApp)
        #expect(before.count == 2)
        #expect(before.allSatisfy { !$0.installed })

        let installed = try QuickActionManager.install(
            in: tmpDir,
            appBundleURL: fakeApp,
            refreshServices: false
        )
        #expect(installed.count == 2)

        let after = QuickActionManager.allStatuses(in: tmpDir, appBundleURL: fakeApp)
        #expect(after.allSatisfy { $0.installed && $0.upToDate })

        // Validate Info.plist & document.wflow structure for both workflows
        for kind in QuickActionKind.allCases {
            let wf = QuickActionManager.workflowURL(for: kind, in: tmpDir)
            let infoData = try Data(contentsOf: wf.appendingPathComponent("Contents/Info.plist"))
            let infoObj = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
            let services = infoObj?["NSServices"] as? [[String: Any]]
            #expect(services?.count == 1)
            let sendTypes = services?.first?["NSSendFileTypes"] as? [String] ?? []
            if kind == .upscale {
                #expect(sendTypes.contains("public.png"))
                #expect(sendTypes.contains("public.mpeg-4"))
            } else {
                #expect(!sendTypes.contains("public.png"))
                #expect(sendTypes.contains("public.mpeg-4"))
                #expect(sendTypes.contains("com.apple.quicktime-movie"))
            }

            let wflowData = try Data(contentsOf: wf.appendingPathComponent("Contents/document.wflow"))
            let wflowObj = try PropertyListSerialization.propertyList(from: wflowData, format: nil) as? [String: Any]
            #expect(wflowObj?["workflowMetaData"] != nil)

            let icon1x = wf.appendingPathComponent("Contents/Resources/\(kind.iconName).png")
            let icon2x = wf.appendingPathComponent("Contents/Resources/\(kind.iconName)@2x.png")
            #expect(FileManager.default.fileExists(atPath: icon1x.path))
            #expect(FileManager.default.fileExists(atPath: icon2x.path))
        }

        let removed = try QuickActionManager.uninstall(in: tmpDir, refreshServices: false)
        #expect(removed[.upscale] == true)
        #expect(removed[.frameGen] == true)
        #expect(QuickActionManager.allStatuses(in: tmpDir, appBundleURL: fakeApp).allSatisfy { !$0.installed })
    }

    @Test("QuickActionManager request handoff, URL parsing, and collision-safe naming")
    func quickActionRequestAndNaming() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("upsclr-qa-req-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let req = QuickActionRequest(
            action: .frameGen,
            filePaths: ["/tmp/clip.mp4"],
            instant: true
        )
        try QuickActionManager.saveRequest(req, in: tmpDir)

        let triggerURL = QuickActionManager.quickActionTriggerURL(requestID: req.id)
        #expect(QuickActionManager.parseQuickActionRequestID(from: triggerURL) == req.id)
        #expect(QuickActionManager.parseQuickActionRequestID(from: URL(string: "upsclr://quick-action?id=../evil")!) == nil)

        let loaded = QuickActionManager.loadRequest(id: req.id, in: tmpDir, consume: true)
        #expect(loaded?.id == req.id)
        #expect(loaded?.action == .frameGen)
        #expect(loaded?.instant == true)
        #expect(loaded?.filePaths == ["/tmp/clip.mp4"])
        #expect(QuickActionManager.loadRequest(id: req.id, in: tmpDir, consume: true) == nil)

        // Collision-safe output naming
        let src = tmpDir.appendingPathComponent("photo.jpg")
        let first = QuickActionManager.uniqueOutputURL(for: src, suffix: "_upscaled", fileExtension: "jpg")
        #expect(first.lastPathComponent == "photo_upscaled.jpg")
        FileManager.default.createFile(atPath: first.path, contents: Data())

        let second = QuickActionManager.uniqueOutputURL(for: src, suffix: "_upscaled", fileExtension: "jpg")
        #expect(second.lastPathComponent == "photo_upscaled 2.jpg")
        FileManager.default.createFile(atPath: second.path, contents: Data())

        let third = QuickActionManager.uniqueOutputURL(for: src, suffix: "_upscaled", fileExtension: "jpg")
        #expect(third.lastPathComponent == "photo_upscaled 3.jpg")

        // Video suffix for frame-gen-only vs spatial upscale
        #expect(QuickActionManager.outputSuffixForVideo(baseSuffix: "_upscaled", scale: 1, targetFPS: .fixed(60), sourceFPS: 30) == "_60fps")
        #expect(QuickActionManager.outputSuffixForVideo(baseSuffix: "_upscaled", scale: 2, targetFPS: .fixed(60), sourceFPS: 30) == "_upscaled")

        // Config quick-action key validation
        var cfg = UpsclrConfig.default
        try cfg.set(value: "instant", for: .quickAction)
        #expect(cfg.quickActionBehavior == .instant)
        try cfg.set(value: "app", for: .quickAction)
        #expect(cfg.quickActionBehavior == .app)
        #expect(throws: UpsclrError.self) {
            try cfg.set(value: "invalid", for: .quickAction)
        }
    }
}
