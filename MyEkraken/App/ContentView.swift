import SwiftUI

extension AudioSourceDescriptor {
    var displayName: String {
        switch self {
        case let .inputDevice(_, name): return name
        case .systemAudio: return "Mac Speakers (System Audio)"
        case let .application(_, name): return name
        case let .file(_, name): return name
        }
    }
}

struct ContentView: View {
    @Bindable var model: AppModel
    var body: some View {
        ZStack(alignment: .topTrailing) {
            MetalVisualizerView(configuration: model.selectedPreset.renderConfiguration, snapshots: model.analyzer.snapshots, waveforms: model.audioHub.waveforms).ignoresSafeArea()
            Button {
                model.inspectorVisible.toggle()
            } label: {
                Label(model.inspectorVisible ? "Hide Controls" : "Show Controls", systemImage: model.inspectorVisible ? "sidebar.right" : "sidebar.left")
            }
            .buttonStyle(.bordered)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if model.inspectorVisible { InspectorView(model: model).frame(width: 320).padding() }
        }
    }
}

struct InspectorView: View {
    @Bindable var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MyEkraken").font(.title2.bold())
            Text(statusText).foregroundStyle(statusColor)
            if model.diagnosticsVisible {
                Text("Source: \(model.source?.displayName ?? "none")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Status: \(statusText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Audio seq \(model.diagnosticSequence)  RMS \(model.diagnosticRMS)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Divider()
            Text("Inputs").font(.headline)
            Picker("Input", selection: $model.source) { Text("Select input").tag(Optional<AudioSourceDescriptor>.none); ForEach(model.discoveredSources) { item in Text(item.descriptor.displayName).tag(Optional(item.descriptor)) } }
            Picker("Preset", selection: Binding(get: { model.selectedPreset.id }, set: { id in if let p=model.presetStore.presets.first(where: { $0.id == id }) { model.selectedPreset=p } })) { ForEach(model.presetStore.presets) { p in Text(p.name).tag(p.id) } }
            Picker("Wave", selection: Binding(get: { model.selectedPreset.waveEffect }, set: { model.selectedPreset.waveEffect=$0 })) { ForEach(WaveEffect.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
            Picker("Feedback", selection: Binding(get: { model.selectedPreset.feedbackEffect }, set: { model.selectedPreset.feedbackEffect=$0 })) { ForEach(FeedbackEffect.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
            Picker("Palette", selection: Binding(get: { model.selectedPreset.palette }, set: { model.selectedPreset.palette=$0 })) { ForEach(Palette.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
            Button("Refresh Sources") { model.refreshSources() }
            Button("Resume") { model.resume() }.disabled(model.source == nil)
            Toggle("Diagnostics", isOn: $model.diagnosticsVisible)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
    private var statusText: String {
        switch model.status { case .idle: "Idle"; case .requestingPermission: "Requesting permission…"; case .running: "Running"; case .failed(let message): message }
    }
    private var statusColor: Color {
        switch model.status { case .running: .green; case .failed: .red; default: .secondary }
    }
}
