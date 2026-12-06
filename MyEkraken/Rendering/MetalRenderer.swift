import MetalKit

@MainActor
final class MetalRenderer: NSObject, MTKViewDelegate {
    var configuration: RenderConfiguration
    private let snapshots: AudioFeatureSnapshotStore
    private let waveforms: StereoWaveformSnapshotStore
    private var queue: MTLCommandQueue?
    private var feedbackPipeline: MTLComputePipelineState?
    private var wavePipeline: MTLComputePipelineState?
    private var presentPipeline: MTLComputePipelineState?
    private var textures: [MTLTexture] = []
    struct MetricsSnapshot: Sendable { var fps: Double = 0; var drawableSize = CGSize.zero; var frame: UInt64 = 0; var waveformSequence: UInt64 = 0; var commandBufferFailures: UInt64 = 0 }
    private var metrics = MetricsSnapshot()
    private var lastFrameTime = CACurrentMediaTime()
    var metricsSnapshot: MetricsSnapshot { metrics }
    private var index = 0
    private var frame: UInt64 = 0

    init(configuration: RenderConfiguration, snapshots: AudioFeatureSnapshotStore, waveforms: StereoWaveformSnapshotStore) {
        self.configuration = configuration
        self.snapshots = snapshots
        self.waveforms = waveforms
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard let device = view.device else { return }; queue = queue ?? device.makeCommandQueue()
        do {
            if feedbackPipeline == nil || wavePipeline == nil || presentPipeline == nil { guard let library=device.makeDefaultLibrary(),let feedback=library.makeFunction(name:"feedbackKernel"),let wave=library.makeFunction(name:"waveKernel"),let present=library.makeFunction(name:"presentKernel") else {throw RendererError.pipeline}; feedbackPipeline=try device.makeComputePipelineState(function:feedback);wavePipeline=try device.makeComputePipelineState(function:wave);presentPipeline=try device.makeComputePipelineState(function:present) }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, Int(size.width)), height: max(1, Int(size.height)), mipmapped: false); descriptor.usage = [.shaderRead, .shaderWrite]; descriptor.storageMode = .private; textures = [device.makeTexture(descriptor: descriptor), device.makeTexture(descriptor: descriptor)].compactMap { $0 }; index = 0; clearTextures()
        } catch { textures.removeAll() }
    }
    func draw(in view: MTKView) {
        let f=snapshots.copy();let w=waveforms.copy();let now=CACurrentMediaTime();metrics.fps=1/max(0.0001,now-lastFrameTime);metrics.drawableSize=view.drawableSize;metrics.frame=frame;metrics.waveformSequence=w.sequence;lastFrameTime=now
        guard let drawable=view.currentDrawable,textures.count==2,let queue,let feedbackPipeline,let wavePipeline,let presentPipeline,let commandBuffer=queue.makeCommandBuffer() else{return}
        var u=RenderUniforms(frame:frame,viewportWidth:UInt32(drawable.texture.width),viewportHeight:UInt32(drawable.texture.height),waveID:configuration.waveEffect.shaderID,feedbackID:configuration.feedbackEffect.shaderID,displayID:configuration.displayTransform.shaderID,tableID:configuration.colorTable.shaderID,paletteID:configuration.palette.shaderID,rms:f.rms,peak:f.peak,bass:f.bass,mid:f.mid,treble:f.treble,flux:f.flux,transient:f.transient,waveformSequence:w.sequence)
        encode(commandBuffer,pipeline:feedbackPipeline,input:textures[index],output:textures[index^1],uniforms:&u);encode(commandBuffer,pipeline:wavePipeline,input:textures[index^1],output:textures[index^1],uniforms:&u);encode(commandBuffer,pipeline:presentPipeline,input:textures[index^1],output:drawable.texture,uniforms:&u);commandBuffer.present(drawable);commandBuffer.commit();index^=1;frame&+=1
    }
    private func encode(_ commandBuffer:MTLCommandBuffer,pipeline:MTLComputePipelineState,input:MTLTexture,output:MTLTexture,uniforms:inout RenderUniforms){guard let e=commandBuffer.makeComputeCommandEncoder() else{return};e.setComputePipelineState(pipeline);e.setTexture(input,index:0);e.setTexture(output,index:1);e.setBytes(&uniforms,length:MemoryLayout<RenderUniforms>.stride,index:0);dispatch(e,pipeline:pipeline,width:output.width,height:output.height);e.endEncoding()}

    private func dispatch(_ encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let w = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: max(1, pipeline.maxTotalThreadsPerThreadgroup / w), depth: 1))
    }

    private func clearTextures() {
        guard let queue else { return }
        let device = queue.device
        guard let function = device.makeDefaultLibrary()?.makeFunction(name: "clearKernel"),
              let pipeline = try? device.makeComputePipelineState(function: function),
              let commandBuffer = queue.makeCommandBuffer() else { return }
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

enum RendererError: Error { case pipeline }
struct FeatureUniforms { var frame: UInt64; var seed: Float; var warp: Float; var diffusion: Float; var decay: Float; var audioLevel: Float }
enum AudioRenderMapping {
    static func uniforms(configuration: RenderConfiguration, frame: UInt64, features: AudioFeatureFrame) -> FeatureUniforms {
        let rms = bounded(features.rms)
        let flux = bounded(features.flux)
        let transient = bounded(features.transient)
        let peak = bounded(features.peak)
        let audioLevel = bounded(rms * 24.0 + transient * 0.5 + peak * 0.25)
        return FeatureUniforms(frame: frame,
                               seed: configuration.parameters.intensity * (0.25 + rms * 2.0 + peak * 0.5),
                               warp: configuration.parameters.warp + flux * 2.0,
                               diffusion: min(1, configuration.parameters.diffusion + transient * 0.35),
                               decay: min(1, configuration.parameters.decay + peak * 0.02),
                               audioLevel: audioLevel)
    }

    private static func bounded(_ value: Float) -> Float {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}
