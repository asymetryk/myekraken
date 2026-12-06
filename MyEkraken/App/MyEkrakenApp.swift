import SwiftUI
import Observation

@main
struct MyEkrakenApp: App {
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup("MyEkraken") {
            ContentView(model: model).frame(minWidth: 900, minHeight: 600)
        }
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Toggle Inspector") { model.inspectorVisible.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
    }
}

@MainActor
@Observable
final class AppModel {
    let coordinator = AudioCoordinator()
    let audioHub = RealtimeAudioHub()
    let analyzer: AudioAnalyzer
    let presetStore = PresetStore()
    var inspectorVisible = true
    var diagnosticsVisible = true
    var selectedPreset = VisualPreset.fallback
    var status: AppStatus = .idle
    var source: AudioSourceDescriptor?
    var discoveredSources: [DiscoveredAudioSource] = []
    var diagnosticSequence: UInt64 = 0
    var diagnosticRMS: Float = 0
    private var diagnosticsTask: Task<Void, Never>?

    init() {
        analyzer = AudioAnalyzer(source: audioHub.analysisRing)
        refreshSources()
    }


    func refreshSources() {
        discoveredSources = AudioSourceDiscovery.inputDevices()
        Task { @MainActor in
            discoveredSources += await AudioSourceDiscovery.systemAudioDisplays()
        }
    }
    func resume() {
        guard let source else { return }
        diagnosticsTask?.cancel()
        Task { @MainActor in
            await coordinator.select(source, sink: audioHub)
            let nextStatus = await coordinator.status
            status = nextStatus
            if nextStatus == .running {
                analyzer.start()
                diagnosticsTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    while !Task.isCancelled && self.status == .running {
                        let frame = self.analyzer.snapshots.copy(); self.diagnosticSequence=frame.sequence; self.diagnosticRMS=frame.rms
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            } else {
                analyzer.stop(); diagnosticsTask?.cancel(); diagnosticsTask=nil
            }
        }
    }
    func stop() {
        diagnosticsTask?.cancel()
        diagnosticsTask = nil
        analyzer.stop()
        Task { await coordinator.stop(); status = await coordinator.status }
    }
}
