import AppKit
import Observation
import ScreenCaptureKit
import SwiftUI

@main
struct MyeKrakenApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("MyeKraken") {
            ContentView(model: model)
                .frame(minWidth: 960, minHeight: 640)
        }
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Toggle Inspector") {
                    model.inspectorVisible.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button("Toggle Diagnostics") {
                    model.diagnosticsVisible.toggle()
                }
                .keyboardShortcut("d", modifiers: [.command, .option])

                Button("Toggle Full Screen") {
                    model.toggleFullScreen()
                }
                .keyboardShortcut("f", modifiers: [.command])

                Divider()

                Button("Randomize Preset") {
                    model.randomizePreset()
                }
                .keyboardShortcut("r", modifiers: [.command])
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

    var inputSources: [DiscoveredAudioSource] = []
    var systemSources: [DiscoveredAudioSource] = []
    var applicationSources: [DiscoveredAudioSource] = []
    var fileSources: [DiscoveredAudioSource] = []
    var screenCaptureAuthorized = AudioSourceDiscovery.hasScreenCaptureAccess()

    var isLocked = false
    var autoCycleEnabled = false

    var latestFeatures: AudioFeatureFrame = .zero
    var analyzerMetrics: AudioAnalyzerMetrics = .init()
    var rendererMetrics: MetalRenderer.MetricsSnapshot = .init()

    private var autoController = AutomaticSelectionController()
    private var randomSeed: UInt64 = 0xC740_6A53_BEEF_1234
    private var diagnosticsTask: Task<Void, Never>?
    private var lifecycleGeneration: UInt64 = 0

    var discoveredSources: [DiscoveredAudioSource] {
        inputSources + systemSources + applicationSources + fileSources
    }

    init() {
        analyzer = AudioAnalyzer(source: audioHub.analysisRing)
        if let first = presetStore.presets.first {
            selectedPreset = first
        }
        refreshSources()
    }

    func refreshSources() {
        inputSources = AudioSourceDiscovery.inputDevices()
        fileSources = AudioSourceDiscovery.savedAudioFiles()
        screenCaptureAuthorized = AudioSourceDiscovery.hasScreenCaptureAccess()
        guard screenCaptureAuthorized else {
            systemSources = []
            applicationSources = []
            return
        }
        Task { @MainActor in
            async let displays = AudioSourceDiscovery.systemAudioDisplays()
            async let apps = AudioSourceDiscovery.runningApplications()
            self.systemSources = await displays
            self.applicationSources = await apps
        }
    }

    func requestScreenCapturePermission() {
        _ = AudioSourceDiscovery.requestScreenCaptureAccess()
        status = .requestingPermission
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: true
                )
                screenCaptureAuthorized = true
                systemSources = content.displays.map { display in
                    let id = display.displayID.description
                    return DiscoveredAudioSource(id: "system-\(id)", descriptor: .systemAudio(displayUUID: id))
                }
                applicationSources = await AudioSourceDiscovery.runningApplications()
                status = .idle
            } catch {
                screenCaptureAuthorized = AudioSourceDiscovery.hasScreenCaptureAccess()
                status = .failed(message: "Screen & System Audio permission required: \(error.localizedDescription)")
            }
        }
    }

    func openScreenCaptureSettings() {
        if let url = URL(string: "x-apple.systemsettings:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func resume() {
        guard let source else { return }
        lifecycleGeneration &+= 1
        let token = lifecycleGeneration
        diagnosticsTask?.cancel()
        Task { @MainActor in
            await coordinator.select(source, sink: audioHub)
            guard token == lifecycleGeneration else { return }
            let nextStatus = await coordinator.status
            guard token == lifecycleGeneration else { return }
            status = nextStatus
            if nextStatus == .running {
                analyzer.start()
                startDiagnosticsPolling()
            } else {
                analyzer.stop()
                diagnosticsTask?.cancel()
                diagnosticsTask = nil
            }
        }
    }

    func stop() {
        lifecycleGeneration &+= 1
        let token = lifecycleGeneration
        diagnosticsTask?.cancel()
        diagnosticsTask = nil
        analyzer.stop()
        Task { @MainActor in
            await coordinator.stop()
            guard token == lifecycleGeneration else { return }
            let nextStatus = await coordinator.status
            guard token == lifecycleGeneration, nextStatus == .idle else { return }
            audioHub.reset()
            analyzer.reset(discontinuitySequence: audioHub.currentDiscontinuitySequence)
            status = nextStatus
            latestFeatures = .zero
            analyzerMetrics = analyzer.latestMetrics()
        }
    }

    func importAudioFile(url: URL) {
        do {
            let descriptor = try AudioCoordinator.registerFile(url: url)
            fileSources = AudioSourceDiscovery.savedAudioFiles()
            source = descriptor
            resume()
        } catch {
            status = .failed(message: "Could not bookmark audio file: \(error.localizedDescription)")
        }
    }

    func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    func updateRendererMetrics(_ snapshot: MetalRenderer.MetricsSnapshot) {
        rendererMetrics = snapshot
    }

    func handleRenderFrame(frame: UInt64, features: AudioFeatureFrame) {
        guard autoCycleEnabled else { return }
        var seed = randomSeed
        let shouldMutate = autoController.update(
            frame: frame,
            features: features,
            locked: isLocked,
            seed: &seed
        )
        randomSeed = seed
        if shouldMutate {
            randomizePreset()
        }
    }

    func randomizePreset() {
        var rng = SplitMix64(seed: randomSeed)
        randomSeed = rng.next()
        selectedPreset = PresetRandomizer.mutate(selectedPreset, seed: randomSeed)
    }

    func toggleLock() {
        isLocked.toggle()
        if !isLocked {
            randomizePreset()
        }
    }

    func toggleFieldLock(_ field: PresetField) {
        if selectedPreset.lockedFields.contains(field) {
            selectedPreset.lockedFields.remove(field)
        } else {
            selectedPreset.lockedFields.insert(field)
        }
    }

    func resetAttractorCenter() {
        selectedPreset.parameters.centerX = 0.5
        selectedPreset.parameters.centerY = 0.5
    }

    func saveSelectedPreset() {
        selectedPreset = presetStore.save(selectedPreset)
    }

    func duplicateSelectedPreset() {
        selectedPreset = presetStore.duplicate(selectedPreset)
    }

    func deleteSelectedPreset() {
        guard !presetStore.isBuiltIn(selectedPreset) else { return }
        presetStore.delete(selectedPreset)
        selectedPreset = presetStore.presets.first ?? VisualPreset.fallback
    }

    func handleCanvasShortcut(_ key: String) {
        switch key {
        case "w", "W":
            selectedPreset.waveEffect = nextCase(selectedPreset.waveEffect)
        case "f", "F":
            selectedPreset.feedbackEffect = nextCase(selectedPreset.feedbackEffect)
        case "p", "P":
            selectedPreset.palette = nextCase(selectedPreset.palette)
        case "t", "T":
            selectedPreset.colorTable = nextCase(selectedPreset.colorTable)
        case "d", "D":
            selectedPreset.displayTransform = nextCase(selectedPreset.displayTransform)
        case "!":
            selectedPreset.translationMap = nextCase(selectedPreset.translationMap)
        case "s", "S":
            selectedPreset.paletteModulation.toggle()
        case "l", "L":
            toggleLock()
        case " ":
            randomizePreset()
        default:
            break
        }
    }

    private func nextCase<T: CaseIterable & Equatable>(_ value: T) -> T {
        let all = Array(T.allCases)
        guard let index = all.firstIndex(of: value), !all.isEmpty else { return value }
        return all[(index + 1) % all.count]
    }

    private func startDiagnosticsPolling() {
        diagnosticsTask?.cancel()
        diagnosticsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.status == .running {
                self.latestFeatures = self.analyzer.snapshots.copy()
                self.analyzerMetrics = self.analyzer.latestMetrics()
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
    }
}
