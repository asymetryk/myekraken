import SwiftUI
import UniformTypeIdentifiers

extension AudioSourceDescriptor {
    var displayName: String {
        switch self {
        case let .inputDevice(_, name): return name
        case let .systemAudio(displayID): return "System Audio (Display \(displayID))"
        case let .application(_, name): return "App: \(name)"
        case let .file(_, name): return "File: \(name)"
        }
    }
}

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            MetalVisualizerView(
                configuration: model.selectedPreset.renderConfiguration,
                snapshots: model.analyzer.snapshots,
                waveforms: model.audioHub.waveforms,
                onMetricsUpdate: { snapshot in
                    model.updateRendererMetrics(snapshot)
                },
                onFrameTick: { frame, features in
                    model.handleRenderFrame(frame: frame, features: features)
                },
                onShortcut: { key in
                    model.handleCanvasShortcut(key)
                }
            )
            .ignoresSafeArea()

            if model.diagnosticsVisible {
                DiagnosticsOverlayView(model: model)
                    .frame(width: 280)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            HStack(spacing: 8) {
                Button {
                    model.inspectorVisible.toggle()
                } label: {
                    Label(
                        model.inspectorVisible ? "Hide Controls" : "Show Controls",
                        systemImage: model.inspectorVisible ? "sidebar.right" : "sidebar.left"
                    )
                }
                .buttonStyle(.bordered)

                Button {
                    model.diagnosticsVisible.toggle()
                } label: {
                    Label(
                        model.diagnosticsVisible ? "Hide Diagnostics" : "Diagnostics",
                        systemImage: "waveform.path.ecg"
                    )
                }
                .buttonStyle(.bordered)

                Button {
                    model.toggleFullScreen()
                } label: {
                    Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

            if model.inspectorVisible {
                InspectorView(model: model)
                    .frame(width: 344)
                    .padding()
            }
        }
    }
}

struct InspectorView: View {
    @Bindable var model: AppModel
    @State private var showingFileImporter = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerSection
                Divider()
                audioSection
                Divider()
                presetSection
                Divider()
                autoSelectionSection
                Divider()
                effectsSection
                Divider()
                parametersSection
                Divider()
                diagnosticsSection
                Divider()
                shortcutLegend
            }
            .padding(14)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSources()
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first {
                    model.importAudioFile(url: url)
                }
            case let .failure(error):
                model.status = .failed(message: error.localizedDescription)
            }
        }
    }

    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("MyeKraken")
                    .font(.title3.bold())
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(statusColor)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button {
                model.toggleFullScreen()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.bordered)
            .help("Toggle Full Screen (⌘F)")
        }
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Audio Source")
                .font(.headline)

            Picker("Source", selection: $model.source) {
                Text("Select audio source…").tag(Optional<AudioSourceDescriptor>.none)

                if !model.inputSources.isEmpty {
                    Section("Input Devices") {
                        ForEach(model.inputSources) { item in
                            Text(item.descriptor.displayName).tag(Optional(item.descriptor))
                        }
                    }
                }
                if !model.systemSources.isEmpty {
                    Section("System Audio") {
                        ForEach(model.systemSources) { item in
                            Text(item.descriptor.displayName).tag(Optional(item.descriptor))
                        }
                    }
                }
                if !model.applicationSources.isEmpty {
                    Section("Applications") {
                        ForEach(model.applicationSources) { item in
                            Text(item.descriptor.displayName).tag(Optional(item.descriptor))
                        }
                    }
                }
                if !model.fileSources.isEmpty {
                    Section("Audio Files") {
                        ForEach(model.fileSources) { item in
                            Text(item.descriptor.displayName).tag(Optional(item.descriptor))
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Button(model.status == .running ? "Restart" : "Start") {
                    model.resume()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.source == nil)

                Button("Stop") {
                    model.stop()
                }
                .buttonStyle(.bordered)
                .disabled(model.status == .idle)

                Spacer()

                Button {
                    model.refreshSources()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .help("Refresh Audio Sources")

                Button {
                    showingFileImporter = true
                } label: {
                    Image(systemName: "doc.badge.plus")
                }
                .buttonStyle(.bordered)
                .help("Choose Audio File…")
            }

            if !model.screenCaptureAuthorized {
                HStack(spacing: 6) {
                    Button("Enable System Audio…") {
                        model.requestScreenCapturePermission()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Settings") {
                        model.openScreenCaptureSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Text("Grant Screen & System Audio Recording, then relaunch or refresh sources.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Presets")
                .font(.headline)

            Picker(
                "Preset",
                selection: Binding(
                    get: { model.selectedPreset.id },
                    set: { id in
                        if let found = model.presetStore.presets.first(where: { $0.id == id }) {
                            model.selectedPreset = found
                        }
                    }
                )
            ) {
                ForEach(model.presetStore.presets) { preset in
                    Text(preset.name).tag(preset.id)
                }
            }

            if !model.presetStore.isBuiltIn(model.selectedPreset) {
                TextField("Preset Name", text: $model.selectedPreset.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }

            HStack(spacing: 6) {
                Button("Save") {
                    model.saveSelectedPreset()
                }
                .buttonStyle(.bordered)

                Button("Duplicate") {
                    model.duplicateSelectedPreset()
                }
                .buttonStyle(.bordered)

                Button("Delete", role: .destructive) {
                    model.deleteSelectedPreset()
                }
                .buttonStyle(.bordered)
                .disabled(model.presetStore.isBuiltIn(model.selectedPreset))
            }
            .controlSize(.small)
        }
    }

    private var autoSelectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Auto-Selection")
                .font(.headline)

            HStack(spacing: 10) {
                Toggle("Auto-Cycle", isOn: $model.autoCycleEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Toggle("Lock", isOn: Binding(
                    get: { model.isLocked },
                    set: { newValue in
                        if newValue != model.isLocked {
                            model.toggleLock()
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            Button {
                model.randomizePreset()
            } label: {
                Label("Randomize", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private var effectsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Effects")
                .font(.headline)

            lockableRow(field: .waveEffect) {
                Picker("Wave", selection: $model.selectedPreset.waveEffect) {
                    ForEach(WaveEffect.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            lockableRow(field: .feedbackEffect) {
                Picker("Feedback", selection: $model.selectedPreset.feedbackEffect) {
                    ForEach(FeedbackEffect.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            lockableRow(field: .translationMap) {
                Picker("Translation", selection: $model.selectedPreset.translationMap) {
                    ForEach(TranslationMap.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            lockableRow(field: .displayTransform) {
                Picker("Display", selection: $model.selectedPreset.displayTransform) {
                    ForEach(DisplayTransform.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            lockableRow(field: .colorTable) {
                Picker("Table", selection: $model.selectedPreset.colorTable) {
                    ForEach(ColorTable.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            lockableRow(field: .palette) {
                Picker("Palette", selection: $model.selectedPreset.palette) {
                    ForEach(Palette.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            lockableRow(field: .paletteModulation) {
                Toggle("Palette Modulation", isOn: $model.selectedPreset.paletteModulation)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            lockableRow(field: .overwriteSeeding) {
                Toggle("Classic Overwrite", isOn: $model.selectedPreset.overwriteSeeding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Overwrite retained pixels with table-mapped wave values so waves can carve dark spikes into bright flames.")
            }
            lockableRow(field: .retroGrid) {
                Toggle("Classic 320×200 Grid", isOn: $model.selectedPreset.retroGrid)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Run the feedback buffer on a crisp retro pixel grid with nearest-neighbor sampling.")
            }
        }
    }

    private var parametersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Parameters")
                .font(.headline)

            parameterSlider(
                "Animation Speed",
                value: $model.selectedPreset.parameters.speed,
                field: .speed,
                format: { String(format: "%.2f×", VisualParameters.speedMultiplier(for: $0)) }
            )
            parameterSlider(
                "Audio Influence",
                value: $model.selectedPreset.parameters.audioInfluence,
                field: .audioInfluence,
                format: { String(format: "%.0f%%", $0 * 100) }
            )
            parameterSlider("Intensity", value: $model.selectedPreset.parameters.intensity, field: .intensity)
            parameterSlider("Warp", value: $model.selectedPreset.parameters.warp, field: .warp)
            parameterSlider("Rotation", value: $model.selectedPreset.parameters.rotation, field: .rotation)
            parameterSlider("Diffusion", value: $model.selectedPreset.parameters.diffusion, field: .diffusion)
            parameterSlider("Decay", value: $model.selectedPreset.parameters.decay, field: .decay)
            parameterSlider("Symmetry", value: $model.selectedPreset.parameters.symmetry, field: .symmetry)

            Divider()
                .padding(.vertical, 2)

            HStack {
                Text("Attractor Center")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("Reset") {
                    model.resetAttractorCenter()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(
                    abs(model.selectedPreset.parameters.centerX - 0.5) < 0.001 &&
                    abs(model.selectedPreset.parameters.centerY - 0.5) < 0.001
                )
            }

            parameterSlider(
                "Center X",
                value: $model.selectedPreset.parameters.centerX,
                field: .centerX,
                format: { String(format: "%+.2f", $0 - 0.5) }
            )
            parameterSlider(
                "Center Y",
                value: $model.selectedPreset.parameters.centerY,
                field: .centerY,
                format: { String(format: "%+.2f", $0 - 0.5) }
            )
        }
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Diagnostics", isOn: $model.diagnosticsVisible)
                .font(.headline)
                .controlSize(.small)

            if model.diagnosticsVisible {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Source: \(model.source?.displayName ?? "None")")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Text(String(format: "RMS %.2f  Peak %.2f", model.latestFeatures.rms, model.latestFeatures.peak))
                        Spacer()
                        Text(String(format: "FPS %.0f", model.rendererMetrics.fps))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                    BandSpectrumMiniView(spectrum: model.latestFeatures.bands)
                        .frame(height: 36)

                    Text(
                        String(
                            format: "B %.2f  M %.2f  T %.2f  F %.2f  Beat %.2f",
                            model.latestFeatures.bass,
                            model.latestFeatures.mid,
                            model.latestFeatures.treble,
                            model.latestFeatures.flux,
                            model.latestFeatures.transient
                        )
                    )
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                    HStack {
                        Text(String(format: "Latency %.1f ms", model.analyzerMetrics.latencySeconds * 1000))
                        Spacer()
                        Text("Rate \(Int(model.analyzerMetrics.sampleRate)) Hz")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                    HStack {
                        Text("Drops \(model.analyzerMetrics.droppedSamples)")
                        Spacer()
                        Text("Discont \(model.analyzerMetrics.discontinuitySequence)")
                        Spacer()
                        Text("Backlog \(model.analyzerMetrics.backlogSamples)")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                    HStack {
                        Text(
                            String(
                                format: "Canvas %.0f×%.0f",
                                model.rendererMetrics.drawableSize.width,
                                model.rendererMetrics.drawableSize.height
                            )
                        )
                        Spacer()
                        Text("Frame \(model.rendererMetrics.frame)")
                        if model.rendererMetrics.commandBufferFailures > 0 {
                            Text("GPU Err \(model.rendererMetrics.commandBufferFailures)")
                                .foregroundStyle(.red)
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                    if let rendererError = model.rendererMetrics.rendererError {
                        Text("Renderer error: \(rendererError)")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private var shortcutLegend: some View {
        Text("Canvas keys: w wave · f feedback · ! translate · p palette · t table · d display · s cycle · L lock · Space random")
            .font(.caption2)
            .foregroundStyle(.tertiary)
    }

    private func lockableRow<Content: View>(
        field: PresetField,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 6) {
            content()
            Spacer(minLength: 4)
            fieldLockButton(field)
        }
    }

    private func parameterSlider(
        _ title: String,
        value: Binding<Float>,
        field: PresetField,
        format: (Float) -> String = { String(format: "%.2f", $0) }
    ) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption)
                Spacer()
                Text(format(value.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                fieldLockButton(field)
            }
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Float($0) }
                ),
                in: 0...1
            )
            .controlSize(.small)
        }
    }

    private func fieldLockButton(_ field: PresetField) -> some View {
        let locked = model.selectedPreset.lockedFields.contains(field)
        return Button {
            model.toggleFieldLock(field)
        } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .font(.caption2)
                .foregroundStyle(locked ? .orange : .secondary)
        }
        .buttonStyle(.plain)
        .help(locked ? "Unlock \(field.rawValue) for randomization" : "Lock \(field.rawValue)")
    }

    private var statusText: String {
        switch model.status {
        case .idle: return "Idle"
        case .requestingPermission: return "Requesting permission…"
        case .running: return "Running"
        case let .failed(message): return message
        }
    }

    private var statusColor: Color {
        switch model.status {
        case .running: return .green
        case .failed: return .red
        case .requestingPermission: return .orange
        case .idle: return .secondary
        }
    }
}

private struct DiagnosticsOverlayView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Diagnostics")
                    .font(.caption.bold())
                Spacer()
                Text(String(format: "%.0f FPS", model.rendererMetrics.fps))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text("Source: \(model.source?.displayName ?? "None")")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack {
                Text("Seq \(model.latestFeatures.sequence)")
                Spacer()
                Text(String(format: "RMS %.2f  Peak %.2f", model.latestFeatures.rms, model.latestFeatures.peak))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            BandSpectrumMiniView(spectrum: model.latestFeatures.bands)
                .frame(height: 32)

            Text(
                String(
                    format: "B %.2f  M %.2f  T %.2f  F %.2f  Beat %.2f",
                    model.latestFeatures.bass,
                    model.latestFeatures.mid,
                    model.latestFeatures.treble,
                    model.latestFeatures.flux,
                    model.latestFeatures.transient
                )
            )
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack {
                Text(String(format: "Latency %.1f ms", model.analyzerMetrics.latencySeconds * 1000))
                Spacer()
                Text("Rate \(Int(model.analyzerMetrics.sampleRate)) Hz")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack {
                Text("Drops \(model.analyzerMetrics.droppedSamples)")
                Spacer()
                Text("Discont \(model.analyzerMetrics.discontinuitySequence)")
                Spacer()
                Text("Backlog \(model.analyzerMetrics.backlogSamples)")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack {
                Text(
                    String(
                        format: "Canvas %.0f×%.0f",
                        model.rendererMetrics.drawableSize.width,
                        model.rendererMetrics.drawableSize.height
                    )
                )
                Spacer()
                Text("Frame \(model.rendererMetrics.frame)")
                if model.rendererMetrics.commandBufferFailures > 0 {
                    Text("GPU Err \(model.rendererMetrics.commandBufferFailures)")
                        .foregroundStyle(.red)
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            if let rendererError = model.rendererMetrics.rendererError {
                Text("Renderer error: \(rendererError)")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct BandSpectrumMiniView: View {
    let spectrum: BandSpectrum

    var body: some View {
        Canvas { context, size in
            let barCount = 32
            let spacing: CGFloat = 1.5
            let barWidth = max(1, (size.width - spacing * CGFloat(barCount - 1)) / CGFloat(barCount))
            for i in 0..<barCount {
                let level = CGFloat(min(1, max(0, spectrum[i])))
                let barHeight = max(2, level * size.height)
                let x = CGFloat(i) * (barWidth + spacing)
                let rect = CGRect(x: x, y: size.height - barHeight, width: barWidth, height: barHeight)
                let hue = 0.08 + 0.55 * Double(i) / Double(barCount)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1),
                    with: .color(Color(hue: hue, saturation: 0.85, brightness: 0.45 + 0.55 * Double(level)))
                )
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }
}
