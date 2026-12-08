import AppKit
import MetalKit
import SwiftUI

final class VisualizerMTKView: MTKView {
    var onShortcut: ((String) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window, window.firstResponder == nil || window.firstResponder === window {
            window.makeFirstResponder(self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let blockedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        if !event.modifierFlags.intersection(blockedModifiers).isEmpty {
            super.keyDown(with: event)
            return
        }
        guard let chars = event.characters, !chars.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let handledKeys: Set<String> = ["w", "W", "f", "F", "p", "P", "t", "T", "d", "D", "!", "s", "S", "l", "L", " "]
        if handledKeys.contains(chars) {
            onShortcut?(chars)
        } else {
            super.keyDown(with: event)
        }
    }
}

struct MetalVisualizerView: NSViewRepresentable {
    let configuration: RenderConfiguration
    let snapshots: AudioFeatureSnapshotStore
    let waveforms: StereoWaveformSnapshotStore
    let onMetricsUpdate: (MetalRenderer.MetricsSnapshot) -> Void
    let onFrameTick: (UInt64, AudioFeatureFrame) -> Void
    let onShortcut: (String) -> Void

    func makeCoordinator() -> MetalRenderer {
        let renderer = MetalRenderer(
            configuration: configuration,
            snapshots: snapshots,
            waveforms: waveforms
        )
        renderer.onMetricsUpdate = onMetricsUpdate
        renderer.onFrameTick = onFrameTick
        return renderer
    }

    func makeNSView(context: Context) -> VisualizerMTKView {
        let view = VisualizerMTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.delegate = context.coordinator
        view.onShortcut = onShortcut
        return view
    }

    func updateNSView(_ nsView: VisualizerMTKView, context: Context) {
        context.coordinator.configuration = configuration
        context.coordinator.onMetricsUpdate = onMetricsUpdate
        context.coordinator.onFrameTick = onFrameTick
        nsView.onShortcut = onShortcut
    }
}
