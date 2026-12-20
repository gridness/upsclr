import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreML
import CoreVideo
import Foundation
import VideoToolbox

public actor VideoUpscaleEngine {
    private let registry: ModelRegistry
    private var modelCache: [String: MLModel] = [:]

    public init(registry: ModelRegistry = ModelRegistry()) {
        self.registry = registry
    }

    public func clearCache() {
        modelCache.removeAll()
    }

    public static func resolveOutputURL(
        inputURL: URL,
        explicitOutput: URL?,
        codec: VideoCodec,
        suffix: String
    ) -> URL {
        let ext = codec.fileExtension
        let baseName = inputURL.deletingPathExtension().lastPathComponent

        if let explicitOutput {
            var isDir: ObjCBool = false
            let existsAsDir = FileManager.default.fileExists(atPath: explicitOutput.path, isDirectory: &isDir) && isDir.boolValue
            let looksLikeDir = explicitOutput.hasDirectoryPath || (explicitOutput.pathExtension.isEmpty && existsAsDir)
            if existsAsDir || looksLikeDir {
                return explicitOutput.appendingPathComponent("\(baseName)\(suffix).\(ext)")
            }
            return explicitOutput
        }

        return inputURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(baseName)\(suffix).\(ext)")
    }

    public static func resolvedCodec(for outputURL: URL, configured: VideoCodec, explicitOutput: URL?) -> VideoCodec {
        guard explicitOutput != nil else { return configured }
        switch outputURL.pathExtension.lowercased() {
        case "mov":
            return configured == .prores ? .prores : configured
        case "mp4", "m4v":
            return configured == .prores ? .hevc : configured
        default:
            return configured
        }
    }

    /// Generates an instant single-frame upscaled CGImage preview at a timestamp in the video
    /// so the GUI can display a live before/after split preview before rendering the full video.
    public func previewFrame(
        inputURL: URL,
        atSeconds seconds: Double,
        options: VideoUpscaleOptions
    ) async throws -> (original: CGImage, upscaled: CGImage, engineLabel: String) {
        let cg = try await VideoProbe.extractFrame(url: inputURL, atSeconds: seconds)
        let loaded = ImageIOHelper.load(cgImage: cg, sourceURL: inputURL)

        if options.scale == 1 && !options.targetSize.isSpecified {
            return (cg, cg, "Original Resolution")
        }

        let targetDims = try resolvedVideoDimensions(
            inputWidth: loaded.width,
            inputHeight: loaded.height,
            options: options
        )
        let effectiveScale = options.scale == 1 ? 2 : options.scale
        let imageOpts = UpscaleOptions(
            preset: options.preset,
            scale: effectiveScale,
            modelID: options.modelID,
            targetSize: TargetSize(width: targetDims.width, height: targetDims.height),
            format: .png,
            quality: options.quality,
            tileSize: options.tileSize,
            tileOverlap: options.tileOverlap,
            compute: options.compute,
            preserveMetadata: false
        )

        // Use Apple VT SR for single-frame preview when Apple engine is resolved and ready
        let metadata = try await VideoProbe.inspect(url: inputURL)
        let resolvedEngine = chooseEngine(
            requested: options.engine,
            metadata: metadata,
            options: options,
            appleReady: VideoCapabilities.status().appleSuperResolutionModelState == .ready
        )

        if resolvedEngine == .apple, #available(macOS 26.0, *) {
            let ciContext = PixelBufferTools.makeCIContext()
            let inPool = try PixelBufferTools.makePool(
                width: loaded.width,
                height: loaded.height,
                pixelFormat: kCVPixelFormatType_64RGBAHalf,
                ioSurface: true
            )
            let inBuf = try PixelBufferTools.allocate(from: inPool)
            let ciIn = CIImage(cgImage: cg)
            ciContext.render(
                ciIn,
                to: inBuf,
                bounds: CGRect(x: 0, y: 0, width: loaded.width, height: loaded.height),
                colorSpace: loaded.colorSpace
            )
            let upscaler = try AppleTemporalSRUpscaler(
                inputWidth: loaded.width,
                inputHeight: loaded.height,
                outputWidth: targetDims.width,
                outputHeight: targetDims.height,
                outputPixelFormat: kCVPixelFormatType_32BGRA,
                ciContext: ciContext
            )
            defer { upscaler.finish() }
            let outBuf = try await upscaler.upscaleFrame(inBuf, pts: .zero, isSceneCut: true)
            let ciOut = CIImage(cvPixelBuffer: outBuf)
            guard let outCG = ciContext.createCGImage(
                ciOut,
                from: CGRect(x: 0, y: 0, width: targetDims.width, height: targetDims.height)
            ) else {
                throw UpsclrError.videoError("Could not render Apple SR preview frame.")
            }
            return (cg, outCG, upscaler.modelName)
        }

        let imageEngine = UpscaleEngine(registry: registry)
        let result = try await imageEngine.upscale(loaded: loaded, options: imageOpts)
        return (cg, result.image, result.model.displayName)
    }

    public func upscaleVideo(
        inputURL: URL,
        outputURL: URL?,
        outputSuffix: String = "_upscaled",
        overwrite: Bool = false,
        options: VideoUpscaleOptions,
        onProgress: (@Sendable (VideoUpscaleProgress) -> Void)? = nil
    ) async throws -> VideoUpscaleSummary {
        let startTime = CFAbsoluteTimeGetCurrent()
        try Task.checkCancellation()

        guard options.scale == 1 || options.scale == 2 || options.scale == 4
            || options.modelID != nil || options.targetSize.isSpecified
        else {
            throw UpsclrError.invalidScale(options.scale)
        }

        onProgress?(VideoUpscaleProgress(stage: "Inspecting video", completedFrames: 0, totalFrames: 1, fraction: 0.01))
        let metadata = try await VideoProbe.inspect(url: inputURL)

        let desiredDims = try resolvedVideoDimensions(
            inputWidth: metadata.width,
            inputHeight: metadata.height,
            options: options
        )
        let needsSpatialUpscale = desiredDims.width != metadata.width
            || desiredDims.height != metadata.height
            || options.modelID != nil
        let targetFPS = options.frameRateTarget.resolvedTargetFPS(sourceFPS: metadata.nominalFPS)
        let needsFrameGen = options.frameRateTarget.requiresInterpolation(sourceFPS: metadata.nominalFPS)

        if !needsSpatialUpscale && !needsFrameGen {
            throw UpsclrError.videoError(
                "Nothing to do: scale is 1x and target FPS matches source (\(String(format: "%.2f", metadata.nominalFPS)) fps)."
            )
        }

        let destination = Self.resolveOutputURL(
            inputURL: inputURL,
            explicitOutput: outputURL,
            codec: options.codec,
            suffix: outputSuffix
        )
        let effectiveCodec = Self.resolvedCodec(for: destination, configured: options.codec, explicitOutput: outputURL)

        if !overwrite && FileManager.default.fileExists(atPath: destination.path) {
            throw UpsclrError.fileAlreadyExists(destination)
        }

        // Write to temp sibling first, then atomically replace on success so cancelled runs never leave corrupt files
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tempURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString).\(effectiveCodec.fileExtension)")
        defer {
            try? fm.removeItem(at: tempURL)
        }

        // Resolve preset classification
        let classification: ImageClassification? = (options.preset == .auto && options.modelID == nil)
            ? metadata.classification
            : nil
        let effectivePreset = classification?.recommendedPreset ?? options.preset

        // Resolve spatial upscaling engine (Apple Temporal SR vs Core ML vs Passthrough)
        var capStatus = VideoCapabilities.status()
        var chosenEngine = chooseEngine(
            requested: options.engine,
            metadata: metadata,
            options: options,
            appleReady: capStatus.appleSuperResolutionModelState == .ready
        )

        if needsSpatialUpscale && chosenEngine == .apple && capStatus.appleSuperResolutionModelState != .ready {
            if options.allowAppleModelDownload && capStatus.appleSuperResolutionSupported {
                onProgress?(VideoUpscaleProgress(
                    stage: "Downloading Apple Temporal SR model…",
                    completedFrames: 0,
                    totalFrames: metadata.estimatedFrameCount,
                    fraction: 0.02
                ))
                do {
                    try await VideoCapabilities.downloadAppleSuperResolutionModel { pct in
                        onProgress?(VideoUpscaleProgress(
                            stage: String(format: "Downloading Apple SR model (%.0f%%)", pct * 100),
                            completedFrames: 0,
                            totalFrames: metadata.estimatedFrameCount,
                            fraction: 0.02 + 0.04 * pct
                        ))
                    }
                    capStatus = VideoCapabilities.status()
                } catch {
                    if options.engine == .apple {
                        throw error
                    }
                    // In auto mode, fall back gracefully to offline Core ML if OS model download fails
                    chosenEngine = .coreml
                }
            } else if options.engine == .apple {
                throw UpsclrError.videoError(
                    "Apple Temporal SR model is not downloaded yet. Allow download or pass --video-engine coreml for offline use."
                )
            } else {
                chosenEngine = .coreml
            }
        }

        if needsSpatialUpscale && chosenEngine == .apple {
            if #available(macOS 26.0, *), capStatus.appleSuperResolutionSupported {
                if metadata.width > 1920 || metadata.height > 1080 {
                    if options.engine == .apple {
                        throw UpsclrError.videoError(
                            "Apple Temporal SR caps video input at 1920×1080 (input is \(metadata.width)×\(metadata.height)). Use --video-engine coreml."
                        )
                    }
                    chosenEngine = .coreml
                }
            } else {
                if options.engine == .apple {
                    throw UpsclrError.videoError("Apple Temporal Super-Resolution requires macOS 26+ on Apple Silicon.")
                }
                chosenEngine = .coreml
            }
        }

        if needsFrameGen {
            guard #available(macOS 15.4, *), capStatus.frameRateConversionSupported else {
                throw UpsclrError.videoError("Frame generation requires macOS 15.4+ on Apple Silicon with VideoToolbox support.")
            }
            guard desiredDims.width <= 8192 && desiredDims.height <= 4320 else {
                throw UpsclrError.videoError(
                    "Frame generation supports outputs up to 8192×4320 (target is \(desiredDims.width)×\(desiredDims.height))."
                )
            }
        }

        let ciContext = PixelBufferTools.makeCIContext()
        let writerPixelFormat: OSType = (metadata.isHDR && effectiveCodec != .h264)
            ? kCVPixelFormatType_64RGBAHalf
            : kCVPixelFormatType_32BGRA
        let upscalerOutPixelFormat: OSType = needsFrameGen
            ? kCVPixelFormatType_64RGBAHalf
            : writerPixelFormat

        // Instantiate spatial upscaler
        let upscaler: any VideoFrameUpscaler
        if !needsSpatialUpscale {
            upscaler = try PassthroughFrameUpscaler(
                outputWidth: desiredDims.width,
                outputHeight: desiredDims.height,
                outputPixelFormat: upscalerOutPixelFormat,
                ciContext: ciContext
            )
        } else if chosenEngine == .apple, #available(macOS 26.0, *) {
            onProgress?(VideoUpscaleProgress(
                stage: "Starting Apple Temporal SR",
                completedFrames: 0,
                totalFrames: metadata.estimatedFrameCount,
                fraction: 0.06
            ))
            upscaler = try AppleTemporalSRUpscaler(
                inputWidth: metadata.width,
                inputHeight: metadata.height,
                outputWidth: desiredDims.width,
                outputHeight: desiredDims.height,
                outputPixelFormat: upscalerOutPixelFormat,
                ciContext: ciContext
            )
        } else {
            let effectiveScaleNeeded: Int = {
                let ratio = max(
                    Double(desiredDims.width) / Double(metadata.width),
                    Double(desiredDims.height) / Double(metadata.height)
                )
                return ratio <= 2.0 ? 2 : 4
            }()
            let descriptor = try registry.resolveModel(
                preset: effectivePreset,
                requestedScale: effectiveScaleNeeded,
                explicitModelID: options.modelID
            )
            onProgress?(VideoUpscaleProgress(
                stage: "Loading \(descriptor.displayName)",
                completedFrames: 0,
                totalFrames: metadata.estimatedFrameCount,
                fraction: 0.06
            ))
            let effectiveCompute = (options.compute == .all) ? (descriptor.preferredCompute ?? .all) : options.compute
            let mlModel = try loadMLModel(for: descriptor, compute: effectiveCompute)
            let tileSize = chooseTileSize(
                for: descriptor,
                requested: options.tileSize,
                width: metadata.width,
                height: metadata.height
            )
            upscaler = try CoreMLVideoFrameUpscaler(
                descriptor: descriptor,
                mlModel: mlModel,
                inputWidth: metadata.width,
                inputHeight: metadata.height,
                outputWidth: desiredDims.width,
                outputHeight: desiredDims.height,
                outputPixelFormat: upscalerOutPixelFormat,
                tileSize: tileSize,
                tileOverlap: options.tileOverlap,
                ciContext: ciContext
            )
        }
        defer { upscaler.finish() }

        // Open AVAssetReader and AVAssetWriter
        let asset = AVURLAsset(url: inputURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw UpsclrError.videoError("No video track found in \(inputURL.lastPathComponent).")
        }
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let audioTracks = options.preserveAudio ? ((try? await asset.loadTracks(withMediaType: .audio)) ?? []) : []

        let readerVideoPixelFormat: OSType = metadata.isHDR
            ? kCVPixelFormatType_64RGBAHalf
            : kCVPixelFormatType_32BGRA

        let videoOnlyReader = try AVAssetReader(asset: asset)
        let cleanVideoOut = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: readerVideoPixelFormat,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
        )
        cleanVideoOut.alwaysCopiesSampleData = false
        guard videoOnlyReader.canAdd(cleanVideoOut) else {
            throw UpsclrError.videoError("Cannot add video track reader output.")
        }
        videoOnlyReader.add(cleanVideoOut)

        let writer = try AVAssetWriter(outputURL: tempURL, fileType: effectiveCodec.avFileType)
        let videoSettings = buildVideoWriterSettings(
            codec: effectiveCodec,
            width: desiredDims.width,
            height: desiredDims.height,
            fps: targetFPS,
            quality: options.quality,
            isHDR: metadata.isHDR
        )
        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoWriterInput.expectsMediaDataInRealTime = false

        let adaptorAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: writerPixelFormat,
            kCVPixelBufferWidthKey as String: desiredDims.width,
            kCVPixelBufferHeightKey as String: desiredDims.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoWriterInput,
            sourcePixelBufferAttributes: adaptorAttrs
        )

        guard writer.canAdd(videoWriterInput) else {
            throw UpsclrError.videoError("Cannot configure video writer for codec \(effectiveCodec.displayName).")
        }
        writer.add(videoWriterInput)

        // Separate dedicated audio reader for compressed sample passthrough (zero audio re-encode, no interleaving stall)
        var audioPreserved = false
        var audioReaderAndInput: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)?
        if let audioTrack = audioTracks.first {
            let audioFormatHints = (try? await audioTrack.load(.formatDescriptions))?.first
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormatHints)
            aIn.expectsMediaDataInRealTime = false
            if writer.canAdd(aIn), let aReader = try? AVAssetReader(asset: asset) {
                let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
                aOut.alwaysCopiesSampleData = false
                if aReader.canAdd(aOut) {
                    aReader.add(aOut)
                    writer.add(aIn)
                    audioReaderAndInput = (aReader, aOut, aIn)
                    audioPreserved = true
                }
            }
        }

        // Copy container-level metadata if available
        if let commonMeta = try? await asset.load(.metadata), !commonMeta.isEmpty {
            writer.metadata = commonMeta
        }

        guard videoOnlyReader.startReading() else {
            throw UpsclrError.videoError(videoOnlyReader.error?.localizedDescription ?? "Failed to start video reader.")
        }
        guard writer.startWriting() else {
            videoOnlyReader.cancelReading()
            throw UpsclrError.videoError(writer.error?.localizedDescription ?? "Failed to start writing video.")
        }

        let audioCopyBox: AudioPassthroughWorker?
        if let pair = audioReaderAndInput {
            audioCopyBox = AudioPassthroughWorker(reader: pair.reader, output: pair.output, input: pair.input)
        } else {
            audioCopyBox = nil
        }

        let orientedPool = try PixelBufferTools.makePool(
            width: metadata.width,
            height: metadata.height,
            pixelFormat: readerVideoPixelFormat,
            ioSurface: true
        )
        let sceneCutPool = try PixelBufferTools.makePool(
            width: 32,
            height: 18,
            pixelFormat: kCVPixelFormatType_32BGRA,
            ioSurface: false
        )
        let writerConvertPool = try PixelBufferTools.makePool(
            width: desiredDims.width,
            height: desiredDims.height,
            pixelFormat: writerPixelFormat,
            ioSurface: true
        )

        // Helper to append a CVPixelBuffer cleanly to AVAssetWriter (synchronous so actor isolation is preserved)
        func writeFrameSync(_ buffer: CVPixelBuffer, at pts: CMTime) throws {
            let readyBuf: CVPixelBuffer
            if CVPixelBufferGetPixelFormatType(buffer) == writerPixelFormat
                && CVPixelBufferGetWidth(buffer) == desiredDims.width
                && CVPixelBufferGetHeight(buffer) == desiredDims.height
            {
                readyBuf = buffer
            } else {
                let dst = try PixelBufferTools.allocate(from: writerConvertPool)
                PixelBufferTools.render(
                    source: buffer,
                    targetWidth: desiredDims.width,
                    targetHeight: desiredDims.height,
                    into: dst,
                    ciContext: ciContext
                )
                readyBuf = dst
            }
            if !pixelAdaptor.append(readyBuf, withPresentationTime: pts) {
                throw UpsclrError.videoError(
                    writer.error?.localizedDescription ?? "AVAssetWriter failed to append frame at \(CMTimeGetSeconds(pts))s."
                )
            }
        }

        // Helper to orient raw decoded sample buffer upright
        func readNextOrientedFrame() throws -> (buffer: CVPixelBuffer, pts: CMTime)? {
            guard let sample = cleanVideoOut.copyNextSampleBuffer() else {
                return nil
            }
            guard let rawBuf = CMSampleBufferGetImageBuffer(sample) else {
                return nil
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let rawW = CVPixelBufferGetWidth(rawBuf)
            let rawH = CVPixelBufferGetHeight(rawBuf)
            if preferredTransform.isIdentity && rawW == metadata.width && rawH == metadata.height {
                return (rawBuf, pts)
            }
            let upright = try PixelBufferTools.allocate(from: orientedPool)
            PixelBufferTools.render(
                source: rawBuf,
                preferredTransform: preferredTransform,
                targetWidth: metadata.width,
                targetHeight: metadata.height,
                into: upright,
                ciContext: ciContext
            )
            return (upright, pts)
        }

        let processingStart = CFAbsoluteTimeGetCurrent()
        let totalExpectedIn = max(1, metadata.estimatedFrameCount)
        var inputFramesRead = 0
        var outputFramesWritten = 0
        var sessionStarted = false
        var previousSig: [UInt8]? = nil
        var audioStarted = false

        func ensureSessionStarted(at pts: CMTime) {
            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }
            if !audioStarted, let audioCopyBox {
                audioCopyBox.start()
                audioStarted = true
            }
        }

        defer {
            audioCopyBox?.cancel()
            videoOnlyReader.cancelReading()
        }

        func reportProgress(stagePrefix: String) {
            let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - processingStart)
            let procFPS = Double(inputFramesRead) / elapsed
            let remaining = max(0, totalExpectedIn - inputFramesRead)
            let eta = procFPS > 0.05 ? Double(remaining) / procFPS : nil
            let frac = 0.08 + 0.89 * min(1.0, Double(inputFramesRead) / Double(totalExpectedIn))
            onProgress?(VideoUpscaleProgress(
                stage: "\(stagePrefix) \(inputFramesRead)/\(totalExpectedIn)",
                completedFrames: inputFramesRead,
                totalFrames: totalExpectedIn,
                fraction: frac,
                processingFPS: procFPS,
                etaSeconds: eta
            ))
        }

        if needsFrameGen, #available(macOS 15.4, *) {
            let interpolator = try VideoFrameInterpolator(
                width: desiredDims.width,
                height: desiredDims.height,
                ciContext: ciContext
            )
            defer { interpolator.finish() }

            let timescale: CMTimeScale = 60000
            let stepSeconds = 1.0 / targetFPS

            // Read and upscale first source frame
            guard let firstRaw = try readNextOrientedFrame() else {
                throw UpsclrError.videoError("Video contains no readable frames.")
            }
            let firstPTS = firstRaw.pts
            ensureSessionStarted(at: firstPTS)

            previousSig = PixelBufferTools.lumaSignature(for: firstRaw.buffer, ciContext: ciContext, scratchPool: sceneCutPool)
            let firstUpscaled = try await upscaler.upscaleFrame(firstRaw.buffer, pts: firstPTS, isSceneCut: true)
            var prevVTFrame = try interpolator.prepareFrame(from: firstUpscaled, pts: firstPTS)
            var prevTime = CMTimeGetSeconds(firstPTS)
            inputFramesRead = 1

            // Emit first frame
            while !videoWriterInput.isReadyForMoreMediaData {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(2))
            }
            try writeFrameSync(prevVTFrame.buffer, at: firstPTS)
            outputFramesWritten = 1
            var nextOutIndex = 1
            let startSeconds = prevTime
            var lastWasCut = true
            reportProgress(stagePrefix: "Frame")

            while let nextRaw = try readNextOrientedFrame() {
                try Task.checkCancellation()
                let nextPTS = nextRaw.pts
                let nextTime = CMTimeGetSeconds(nextPTS)
                let curSig = PixelBufferTools.lumaSignature(for: nextRaw.buffer, ciContext: ciContext, scratchPool: sceneCutPool)
                let isCut = PixelBufferTools.isSceneCut(previous: previousSig, current: curSig)
                previousSig = curSig

                let nextUpscaled = try await upscaler.upscaleFrame(nextRaw.buffer, pts: nextPTS, isSceneCut: isCut)
                let nextVTFrame = try interpolator.prepareFrame(from: nextUpscaled, pts: nextPTS)
                inputFramesRead += 1

                let dt = nextTime - prevTime
                if dt > 1e-5 {
                    var phasesToInterp: [Float] = []
                    var ptsToInterp: [CMTime] = []
                    var schedule: [(kind: Int, pts: CMTime)] = [] // 0 = prev, 1 = next, 2+idx = interp

                    while true {
                        let tOut = startSeconds + Double(nextOutIndex) * stepSeconds
                        if tOut > nextTime + stepSeconds * 0.05 {
                            break
                        }
                        let rawPhase = (tOut - prevTime) / dt
                        let outPTS = CMTime(seconds: tOut, preferredTimescale: timescale)
                        if rawPhase <= 0.02 {
                            schedule.append((0, outPTS))
                        } else if rawPhase >= 0.98 {
                            schedule.append((1, outPTS))
                        } else if isCut {
                            // Never smear optical flow across a hard scene cut; hold nearest frame
                            schedule.append((rawPhase < 0.5 ? 0 : 1, outPTS))
                        } else {
                            let idx = phasesToInterp.count
                            phasesToInterp.append(Float(rawPhase))
                            ptsToInterp.append(outPTS)
                            schedule.append((2 + idx, outPTS))
                        }
                        nextOutIndex += 1
                    }

                    let interpBuffers: [CVPixelBuffer]
                    if !phasesToInterp.isEmpty {
                        interpBuffers = try await interpolator.interpolate(
                            from: prevVTFrame,
                            to: nextVTFrame,
                            phases: phasesToInterp,
                            outputPTS: ptsToInterp,
                            isSequential: !lastWasCut && !isCut
                        )
                        lastWasCut = false
                    } else {
                        interpBuffers = []
                        if isCut { lastWasCut = true }
                    }

                    for item in schedule {
                        let buf: CVPixelBuffer
                        if item.kind == 0 {
                            buf = prevVTFrame.buffer
                        } else if item.kind == 1 {
                            buf = nextVTFrame.buffer
                        } else {
                            buf = interpBuffers[item.kind - 2]
                        }
                        while !videoWriterInput.isReadyForMoreMediaData {
                            try Task.checkCancellation()
                            try await Task.sleep(for: .milliseconds(2))
                        }
                        try writeFrameSync(buf, at: item.pts)
                        outputFramesWritten += 1
                    }
                }

                prevVTFrame = nextVTFrame
                prevTime = nextTime
                reportProgress(stagePrefix: "Frame")
            }
        } else {
            // Spatial upscaling only (preserve exact source timestamps)
            while let raw = try readNextOrientedFrame() {
                try Task.checkCancellation()
                ensureSessionStarted(at: raw.pts)
                let curSig = PixelBufferTools.lumaSignature(for: raw.buffer, ciContext: ciContext, scratchPool: sceneCutPool)
                let isCut = (previousSig == nil) || PixelBufferTools.isSceneCut(previous: previousSig, current: curSig)
                previousSig = curSig

                let upscaled = try await upscaler.upscaleFrame(raw.buffer, pts: raw.pts, isSceneCut: isCut)
                while !videoWriterInput.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(2))
                }
                try writeFrameSync(upscaled, at: raw.pts)
                inputFramesRead += 1
                outputFramesWritten += 1
                reportProgress(stagePrefix: "Frame")
            }
        }

        videoWriterInput.markAsFinished()
        if let audioCopyBox {
            await audioCopyBox.waitUntilFinished()
        }

        onProgress?(VideoUpscaleProgress(
            stage: "Finalizing video",
            completedFrames: inputFramesRead,
            totalFrames: max(inputFramesRead, 1),
            fraction: 0.98
        ))

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw UpsclrError.videoError(writer.error?.localizedDescription ?? "AVAssetWriter did not complete.")
        }

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: tempURL, to: destination)

        let outputBytes = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        onProgress?(VideoUpscaleProgress(
            stage: "Done",
            completedFrames: inputFramesRead,
            totalFrames: max(inputFramesRead, 1),
            fraction: 1.0
        ))

        return VideoUpscaleSummary(
            inputPath: inputURL.path,
            outputPath: destination.path,
            engineUsed: upscaler.engineID,
            modelID: upscaler.modelID,
            modelName: upscaler.modelName,
            preset: options.preset.rawValue,
            resolvedPreset: effectivePreset.rawValue,
            classificationReason: classification?.reason,
            inputWidth: metadata.width,
            inputHeight: metadata.height,
            outputWidth: desiredDims.width,
            outputHeight: desiredDims.height,
            inputFPS: (metadata.nominalFPS * 100).rounded() / 100,
            outputFPS: (targetFPS * 100).rounded() / 100,
            frameGenUsed: needsFrameGen,
            inputFrames: inputFramesRead,
            outputFrames: outputFramesWritten,
            codec: effectiveCodec.rawValue,
            audioPreserved: audioPreserved,
            elapsedSeconds: (elapsed * 1000).rounded() / 1000,
            outputBytes: outputBytes
        )
    }

    // MARK: - Helpers

    private func chooseEngine(
        requested: VideoEnginePreference,
        metadata: VideoMetadata,
        options: VideoUpscaleOptions,
        appleReady: Bool
    ) -> VideoEnginePreference {
        switch requested {
        case .apple:
            return .apple
        case .coreml:
            return .coreml
        case .auto:
            // Explicit Core ML model override always uses Core ML
            if let modelID = options.modelID, !modelID.isEmpty {
                return .coreml
            }
            // Art / anime / screen recordings look sharper with Upsclr's Art/SPAN models
            let effectivePreset = options.preset == .auto ? metadata.classification.recommendedPreset : options.preset
            if effectivePreset == .art {
                return .coreml
            }
            // Apple Temporal SR caps video input at 1920x1080 and requires macOS 26+
            guard #available(macOS 26.0, *),
                  VTSuperResolutionScalerConfiguration.isSupported,
                  metadata.width <= 1920,
                  metadata.height <= 1080
            else {
                return .coreml
            }
            if appleReady || options.allowAppleModelDownload {
                return .apple
            }
            return .coreml
        }
    }

    private func resolvedVideoDimensions(
        inputWidth: Int,
        inputHeight: Int,
        options: VideoUpscaleOptions
    ) throws -> (width: Int, height: Int) {
        let raw: (width: Int, height: Int)
        if options.targetSize.isSpecified {
            raw = try options.targetSize.resolvedDimensions(
                inputWidth: inputWidth,
                inputHeight: inputHeight,
                fallbackScale: max(1, options.scale)
            )
        } else if let modelID = options.modelID, let desc = try? registry.model(id: modelID) {
            raw = (inputWidth * desc.scale, inputHeight * desc.scale)
        } else {
            raw = (inputWidth * options.scale, inputHeight * options.scale)
        }
        // Video encoders require even dimensions
        let evenW = max(2, (raw.width + 1) & ~1)
        let evenH = max(2, (raw.height + 1) & ~1)
        return (evenW, evenH)
    }

    private func chooseTileSize(
        for descriptor: ModelDescriptor,
        requested: Int?,
        width: Int,
        height: Int
    ) -> Int {
        if let requested {
            return descriptor.nearestSupportedTileSize(requested: requested)
        }
        if max(width, height) <= 256, descriptor.tileSizes.contains(256) {
            return 256
        }
        return descriptor.defaultTileSize
    }

    private func loadMLModel(for descriptor: ModelDescriptor, compute: ComputePreference) throws -> MLModel {
        let key = "\(descriptor.modelURL.path)::\(compute.rawValue)"
        if let cached = modelCache[key] {
            return cached
        }
        let compiledURL: URL
        if descriptor.modelURL.pathExtension.lowercased() == "mlpackage" {
            let fm = FileManager.default
            let cacheBase = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
            let cacheDir = cacheBase.appendingPathComponent("\(UpsclrInfo.bundleIdentifier)/CompiledModels", isDirectory: true)
            try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            let name = descriptor.modelURL.deletingPathExtension().lastPathComponent
            let target = cacheDir.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
            if !fm.fileExists(atPath: target.path) {
                let tmp = try MLModel.compileModel(at: descriptor.modelURL)
                defer { try? fm.removeItem(at: tmp) }
                try fm.copyItem(at: tmp, to: target)
            }
            compiledURL = target
        } else {
            compiledURL = descriptor.modelURL
        }

        let config = MLModelConfiguration()
        config.computeUnits = compute.mlComputeUnits
        let model = try MLModel(contentsOf: compiledURL, configuration: config)
        modelCache[key] = model
        return model
    }

    private func buildVideoWriterSettings(
        codec: VideoCodec,
        width: Int,
        height: Int,
        fps: Double,
        quality: Double,
        isHDR: Bool
    ) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]

        if isHDR && codec == .hevc {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }

        if codec.supportsQualitySlider {
            let pixelsPerSecond = Double(width * height) * max(fps, 1.0)
            // Scale target bitrate cleanly with resolution, frame rate, and quality (0.1..1.0)
            let bpp: Double = codec == .hevc ? 0.14 : 0.22
            let qualityMult = 0.35 + 1.35 * min(max(quality, 0.1), 1.0)
            let bitrate = max(1_500_000, Int((pixelsPerSecond * bpp * qualityMult).rounded()))
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
            ]
            if codec == .hevc && isHDR {
                compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            } else if codec == .h264 {
                compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            }
            settings[AVVideoCompressionPropertiesKey] = compression
        }

        return settings
    }
}

/// Streams compressed audio sample buffers from a dedicated AVAssetReader to AVAssetWriterInput
/// on a serial DispatchQueue using `requestMediaDataWhenReady(on:)`, avoiding any interleaving stalls.
private final class AudioPassthroughWorker: @unchecked Sendable {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "com.gridness.upsclr.audio-passthrough", qos: .utility)
    private let group = DispatchGroup()
    private var started = false
    private var finished = false
    private var cancelled = false

    init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) {
        self.reader = reader
        self.output = output
        self.input = input
    }

    func start() {
        queue.sync {
            guard !started else { return }
            started = true
            group.enter()
        }

        guard reader.startReading() else {
            finishLocked()
            return
        }

        input.requestMediaDataWhenReady(on: queue) { [weak self] in
            guard let self else { return }
            while self.input.isReadyForMoreMediaData {
                if self.cancelled {
                    self.finishOnQueue()
                    return
                }
                if let sample = self.output.copyNextSampleBuffer() {
                    if !self.input.append(sample) {
                        self.finishOnQueue()
                        return
                    }
                } else {
                    self.finishOnQueue()
                    return
                }
            }
        }
    }

    func cancel() {
        queue.sync {
            cancelled = true
            if started && !finished {
                finishOnQueue()
            } else if !started {
                reader.cancelReading()
            }
        }
    }

    func waitUntilFinished() async {
        await withCheckedContinuation { continuation in
            group.notify(queue: queue) {
                continuation.resume()
            }
        }
    }

    private func finishLocked() {
        queue.sync {
            finishOnQueue()
        }
    }

    private func finishOnQueue() {
        guard !finished else { return }
        finished = true
        input.markAsFinished()
        reader.cancelReading()
        group.leave()
    }
}
