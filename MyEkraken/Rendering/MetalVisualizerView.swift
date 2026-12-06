import SwiftUI
import MetalKit

struct MetalVisualizerView: NSViewRepresentable {
    let configuration: RenderConfiguration
    let snapshots: AudioFeatureSnapshotStore
    let waveforms: StereoWaveformSnapshotStore

    func makeCoordinator() -> MetalRenderer { MetalRenderer(configuration: configuration, snapshots: snapshots, waveforms: waveforms) }
    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.delegate = context.coordinator
        return view
    }
    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.configuration = configuration
    }
}
