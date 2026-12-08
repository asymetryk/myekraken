import Dispatch
import MetalKit
import ShaderTypes

@MainActor
final class MetalRenderer: NSObject, MTKViewDelegate {
    struct MetricsSnapshot: Sendable, Equatable {
        var fps: Double = 0
        var drawableSize = CGSize.zero
        var frame: UInt64 = 0
        var waveformSequence: UInt64 = 0
        var commandBufferFailures: UInt64 = 0
        var rendererError: String?
    }

    var configuration: RenderConfiguration
    var onMetricsUpdate: ((MetricsSnapshot) -> Void)?
    var onFrameTick: ((UInt64, AudioFeatureFrame) -> Void)?

    private let snapshots: AudioFeatureSnapshotStore
    private let waveforms: StereoWaveformSnapshotStore
    private var waveSimulation = WaveSimulationState()
    private var queue: MTLCommandQueue?
    private var translatePipeline: MTLComputePipelineState?
    private var feedbackPipeline: MTLComputePipelineState?
    private var wavePipeline: MTLComputePipelineState?
    private var presentPipeline: MTLComputePipelineState?
    private var textures: [MTLTexture] = []
    private var waveformBuffers: [MTLBuffer] = []
    private var paletteBuffers: [MTLBuffer] = []
    private var tableBuffers: [MTLBuffer] = []
    private var waveStateBuffers: [MTLBuffer] = []
    private var simulationDevice: MTLDevice?
    private var lastDrawableSize = CGSize.zero
    private var currentRetroGrid = false
    private var metrics = MetricsSnapshot()
    private var lastFrameTime = CACurrentMediaTime()
    private var lastMetricsPublishTime: CFTimeInterval = 0
    private var simulationTime: Double = 0
    private var waveformPeakEnvelope: Float = 0.12
    private var index = 0
    private var frame: UInt64 = 0
    private let inFlight = DispatchSemaphore(value: 3)

    var metricsSnapshot: MetricsSnapshot { metrics }

    init(
        configuration: RenderConfiguration,
        snapshots: AudioFeatureSnapshotStore,
        waveforms: StereoWaveformSnapshotStore
    ) {
        self.configuration = configuration
        self.snapshots = snapshots
        self.waveforms = waveforms
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard let device = view.device else { return }
        simulationDevice = device
        lastDrawableSize = size
        queue = queue ?? device.makeCommandQueue()
        do {
            try makePipelines(device: device)
            try makeResources(device: device, size: size, retroGrid: configuration.retroGrid)
            metrics.drawableSize = size
            metrics.rendererError = nil
        } catch {
            textures.removeAll()
            waveformBuffers.removeAll()
            paletteBuffers.removeAll()
            tableBuffers.removeAll()
            waveStateBuffers.removeAll()
            metrics.rendererError = error.localizedDescription
        }
        onMetricsUpdate?(metrics)
    }

    func draw(in view: MTKView) {
        let features = snapshots.copy()
        let waveform = waveforms.copy()
        let now = CACurrentMediaTime()
        let dt = max(0.0001, now - lastFrameTime)
        let instantaneousFPS = 1.0 / dt
        metrics.fps = metrics.fps == 0 ? instantaneousFPS : (metrics.fps * 0.85 + instantaneousFPS * 0.15)
        metrics.drawableSize = view.drawableSize
        metrics.frame = frame
        metrics.waveformSequence = waveform.sequence
        lastFrameTime = now

        if now - lastMetricsPublishTime >= 0.1 {
            lastMetricsPublishTime = now
            onMetricsUpdate?(metrics)
        }
        onFrameTick?(frame, features)

        if configuration.retroGrid != currentRetroGrid,
           let device = simulationDevice ?? view.device {
            let targetSize = lastDrawableSize.width > 0 ? lastDrawableSize : view.drawableSize
            do {
                try makeSimulationTextures(device: device, size: targetSize, retroGrid: configuration.retroGrid)
            } catch {
                metrics.rendererError = error.localizedDescription
            }
        }

        guard let drawable = view.currentDrawable,
              textures.count == 3,
              waveformBuffers.count == 3,
              paletteBuffers.count == 3,
              tableBuffers.count == 3,
              waveStateBuffers.count == 3,
              let queue,
              let translatePipeline,
              let feedbackPipeline,
              let wavePipeline,
              let presentPipeline,
              let commandBuffer = queue.makeCommandBuffer() else {
            return
        }

        inFlight.wait()
        let slot = Int(frame % 3)
        let waveformBuffer = waveformBuffers[slot]
        let paletteBuffer = paletteBuffers[slot]
        let tableBuffer = tableBuffers[slot]
        let waveStateBuffer = waveStateBuffers[slot]

        let clampedDT = min(0.05, max(1.0 / 240.0, dt))
        let speedMultiplier = Double(configuration.parameters.speedMultiplier)
        let scaledDT = clampedDT * speedMultiplier
        simulationTime += scaledDT * 60.0

        let normalizedWaveform = autoGainNormalize(waveform, dt: Float(clampedDT))

        waveSimulation.step(
            frame: frame,
            dt: Float(scaledDT),
            waveform: normalizedWaveform,
            features: features,
            parameters: configuration.parameters
        )

        upload(normalizedWaveform, to: waveformBuffer)
        upload(configuration.paletteStops, to: paletteBuffer)
        upload(configuration.intensityTableValues, to: tableBuffer)
        upload(waveSimulation.shaderState, to: waveStateBuffer)

        var uniforms = RenderUniforms(
            configuration: configuration,
            frame: frame,
            viewportWidth: UInt32(drawable.texture.width),
            viewportHeight: UInt32(drawable.texture.height),
            features: features,
            waveformSequence: waveform.sequence,
            simTime: Float(simulationTime)
        )

        let retainedInput = textures[index]
        let feedbackScratch = textures[2]
        let retainedOutput = textures[index ^ 1]

        if configuration.translationMap != .none {
            encode(
                commandBuffer,
                pipeline: translatePipeline,
                input: retainedInput,
                output: retainedOutput,
                uniforms: &uniforms
            )
            encode(
                commandBuffer,
                pipeline: feedbackPipeline,
                input: retainedOutput,
                output: feedbackScratch,
                uniforms: &uniforms
            )
        } else {
            encode(
                commandBuffer,
                pipeline: feedbackPipeline,
                input: retainedInput,
                output: feedbackScratch,
                uniforms: &uniforms
            )
        }

        encodeWave(
            commandBuffer,
            pipeline: wavePipeline,
            input: feedbackScratch,
            output: retainedOutput,
            uniforms: &uniforms,
            waveformBuffer: waveformBuffer,
            tableBuffer: tableBuffer,
            waveStateBuffer: waveStateBuffer
        )

        encode(
            commandBuffer,
            pipeline: presentPipeline,
            input: retainedOutput,
            output: drawable.texture,
            uniforms: &uniforms,
            buffer: paletteBuffer
        )

        let semaphore = inFlight
        commandBuffer.addCompletedHandler { [weak self] commandBuffer in
            defer { semaphore.signal() }
            guard commandBuffer.status == .error else { return }
            let failure = commandBuffer.error?.localizedDescription ?? "Metal command buffer failed."
            Task { @MainActor [weak self, failure] in
                guard let self else { return }
                self.metrics.commandBufferFailures &+= 1
                self.metrics.rendererError = failure
                self.onMetricsUpdate?(self.metrics)
            }
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
        index ^= 1
        frame &+= 1
    }

    private func makePipelines(device: MTLDevice) throws {
        guard translatePipeline == nil ||
              feedbackPipeline == nil ||
              wavePipeline == nil ||
              presentPipeline == nil else {
            return
        }
        guard let library = device.makeDefaultLibrary(),
              let translate = library.makeFunction(name: "translateKernel"),
              let feedback = library.makeFunction(name: "feedbackKernel"),
              let wave = library.makeFunction(name: "waveKernel"),
              let present = library.makeFunction(name: "presentKernel") else {
            throw RendererError.pipeline
        }
        translatePipeline = try device.makeComputePipelineState(function: translate)
        feedbackPipeline = try device.makeComputePipelineState(function: feedback)
        wavePipeline = try device.makeComputePipelineState(function: wave)
        presentPipeline = try device.makeComputePipelineState(function: present)
    }

    nonisolated static func simulationDimensions(for size: CGSize, retroGrid: Bool) -> (width: Int, height: Int) {
        let w = max(1, Int(size.width))
        let h = max(1, Int(size.height))
        guard retroGrid else { return (w, h) }
        let aspect = Double(h) / Double(w)
        let simWidth = 400
        let simHeight = max(180, min(320, Int(round(Double(simWidth) * aspect))))
        return (simWidth, simHeight)
    }

    private func makeSimulationTextures(device: MTLDevice, size: CGSize, retroGrid: Bool) throws {
        let dims = Self.simulationDimensions(for: size, retroGrid: retroGrid)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: dims.width,
            height: dims.height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private

        let newTextures = (0..<3).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        guard newTextures.count == 3 else {
            throw RendererError.resources
        }
        textures = newTextures
        currentRetroGrid = retroGrid
        index = 0
        clearTextures()
    }

    private func makeResources(device: MTLDevice, size: CGSize, retroGrid: Bool) throws {
        try makeSimulationTextures(device: device, size: size, retroGrid: retroGrid)
        let newWaveformBuffers = (0..<3).compactMap { _ in
            device.makeBuffer(length: MemoryLayout<ShaderWaveformBuffer>.stride, options: .storageModeShared)
        }
        let newPaletteBuffers = (0..<3).compactMap { _ in
            device.makeBuffer(length: 256 * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        }
        let newTableBuffers = (0..<3).compactMap { _ in
            device.makeBuffer(length: 256 * MemoryLayout<Float>.stride, options: .storageModeShared)
        }
        let newWaveStateBuffers = (0..<3).compactMap { _ in
            device.makeBuffer(length: MemoryLayout<ShaderWaveState>.stride, options: .storageModeShared)
        }
        guard newWaveformBuffers.count == 3,
              newPaletteBuffers.count == 3,
              newTableBuffers.count == 3,
              newWaveStateBuffers.count == 3 else {
            throw RendererError.resources
        }

        waveformBuffers = newWaveformBuffers
        paletteBuffers = newPaletteBuffers
        tableBuffers = newTableBuffers
        waveStateBuffers = newWaveStateBuffers
    }

    private func encode(
        _ commandBuffer: MTLCommandBuffer,
        pipeline: MTLComputePipelineState,
        input: MTLTexture,
        output: MTLTexture,
        uniforms: inout RenderUniforms,
        buffer: MTLBuffer? = nil
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(output, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
        if let buffer {
            encoder.setBuffer(buffer, offset: 0, index: 1)
        }
        dispatch(encoder, pipeline: pipeline, width: output.width, height: output.height)
        encoder.endEncoding()
    }

    private func encodeWave(
        _ commandBuffer: MTLCommandBuffer,
        pipeline: MTLComputePipelineState,
        input: MTLTexture,
        output: MTLTexture,
        uniforms: inout RenderUniforms,
        waveformBuffer: MTLBuffer,
        tableBuffer: MTLBuffer,
        waveStateBuffer: MTLBuffer
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(output, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
        encoder.setBuffer(waveformBuffer, offset: 0, index: 1)
        encoder.setBuffer(tableBuffer, offset: 0, index: 2)
        encoder.setBuffer(waveStateBuffer, offset: 0, index: 3)
        dispatch(encoder, pipeline: pipeline, width: output.width, height: output.height)
        encoder.endEncoding()
    }

    private func autoGainNormalize(_ waveform: StereoWaveformFrame, dt: Float) -> StereoWaveformFrame {
        var framePeak: Float = 0
        withUnsafeBytes(of: waveform.buffer.left) { raw in
            let ptr = raw.assumingMemoryBound(to: Float.self)
            for i in 0..<StereoWaveformFrame.sampleCount {
                framePeak = max(framePeak, abs(ptr[i]))
            }
        }
        withUnsafeBytes(of: waveform.buffer.right) { raw in
            let ptr = raw.assumingMemoryBound(to: Float.self)
            for i in 0..<StereoWaveformFrame.sampleCount {
                framePeak = max(framePeak, abs(ptr[i]))
            }
        }

        let release = exp(-dt / 1.4)
        let noiseGate: Float = 0.0018
        if framePeak >= noiseGate {
            waveformPeakEnvelope = max(framePeak, waveformPeakEnvelope * release)
        } else {
            waveformPeakEnvelope = max(0.04, waveformPeakEnvelope * release)
            return StereoWaveformFrame(
                sampleRate: waveform.sampleRate,
                hostTime: waveform.hostTime,
                sequence: waveform.sequence,
                discontinuitySequence: waveform.discontinuitySequence
            )
        }

        let gain = min(14.0, 0.86 / max(0.04, waveformPeakEnvelope))
        var result = waveform
        withUnsafeMutableBytes(of: &result.buffer.left) { raw in
            let ptr = raw.assumingMemoryBound(to: Float.self)
            for i in 0..<StereoWaveformFrame.sampleCount {
                ptr[i] = tanh(ptr[i] * gain)
            }
        }
        withUnsafeMutableBytes(of: &result.buffer.right) { raw in
            let ptr = raw.assumingMemoryBound(to: Float.self)
            for i in 0..<StereoWaveformFrame.sampleCount {
                ptr[i] = tanh(ptr[i] * gain)
            }
        }
        return result
    }

    private func upload(_ waveform: StereoWaveformFrame, to buffer: MTLBuffer) {
        var waveformData = waveform.buffer
        withUnsafeBytes(of: &waveformData) { bytes in
            buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: MemoryLayout<ShaderWaveformBuffer>.size)
        }
    }

    private func upload(_ stops: [RGBAStop], to buffer: MTLBuffer) {
        let destination = buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        for index in 0..<256 {
            let stop = stops[index]
            destination[index] = SIMD4(stop.red, stop.green, stop.blue, stop.alpha)
        }
    }

    private func upload(_ values: [Float], to buffer: MTLBuffer) {
        let destination = buffer.contents().assumingMemoryBound(to: Float.self)
        let count = min(256, values.count)
        for index in 0..<count {
            destination[index] = values[index]
        }
    }

    private func upload(_ state: ShaderWaveState, to buffer: MTLBuffer) {
        var copy = state
        withUnsafeBytes(of: &copy) { bytes in
            buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: MemoryLayout<ShaderWaveState>.size)
        }
    }

    private func dispatch(
        _ encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let threadWidth = pipeline.threadExecutionWidth
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(
                width: threadWidth,
                height: max(1, pipeline.maxTotalThreadsPerThreadgroup / threadWidth),
                depth: 1
            )
        )
    }

    private func clearTextures() {
        guard let queue,
              let function = queue.device.makeDefaultLibrary()?.makeFunction(name: "clearKernel"),
              let pipeline = try? queue.device.makeComputePipelineState(function: function),
              let commandBuffer = queue.makeCommandBuffer() else {
            return
        }
        for texture in textures {
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else { continue }
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(texture, index: 0)
            dispatch(encoder, pipeline: pipeline, width: texture.width, height: texture.height)
            encoder.endEncoding()
        }
        commandBuffer.commit()
    }
}

enum RendererError: LocalizedError {
    case pipeline
    case resources

    var errorDescription: String? {
        switch self {
        case .pipeline:
            return "Metal visualizer pipelines are unavailable."
        case .resources:
            return "Metal visualizer resources could not be allocated."
        }
    }
}

enum AudioRenderMapping {
    static func uniforms(
        configuration: RenderConfiguration,
        frame: UInt64,
        features: AudioFeatureFrame
    ) -> RenderUniforms {
        RenderUniforms(
            configuration: configuration,
            frame: frame,
            viewportWidth: 0,
            viewportHeight: 0,
            features: features,
            waveformSequence: 0
        )
    }
}
