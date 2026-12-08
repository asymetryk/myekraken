import Foundation
import Observation

@MainActor
@Observable
final class PresetStore {
    private(set) var presets: [VisualPreset] = []
    private let directory: URL

    init(
        directory: URL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MyeKraken", isDirectory: true)
    ) {
        self.directory = directory
        load()
    }

    func load() {
        var loaded = VisualPreset.builtIns
        let url = directory.appendingPathComponent("presets.json")
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([VisualPreset].self, from: data) {
            let validUsers = decoded
                .compactMap { try? $0.validated() }
                .filter { !VisualPreset.builtInIDs.contains($0.id) }
            loaded += validUsers
        }
        presets = loaded
    }

    func saveUserPresets() {
        let users = presets.filter { !VisualPreset.builtInIDs.contains($0.id) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(users)
            let tmp = directory.appendingPathComponent("presets.tmp")
            let target = directory.appendingPathComponent("presets.json")
            try data.write(to: tmp, options: .atomic)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: tmp, to: target)
        } catch {
            // Persistence errors should not crash interactive preset editing.
        }
    }

    func isBuiltIn(_ preset: VisualPreset) -> Bool {
        VisualPreset.builtInIDs.contains(preset.id)
    }

    @discardableResult
    func save(_ preset: VisualPreset) -> VisualPreset {
        let sanitized = (try? preset.validated()) ?? preset
        if isBuiltIn(sanitized) {
            var copy = sanitized
            copy.id = UUID()
            copy.name = "\(sanitized.name) Custom"
            presets.append(copy)
            saveUserPresets()
            return copy
        }
        if let existingIndex = presets.firstIndex(where: { $0.id == sanitized.id }) {
            presets[existingIndex] = sanitized
        } else {
            presets.append(sanitized)
        }
        saveUserPresets()
        return sanitized
    }

    @discardableResult
    func duplicate(_ preset: VisualPreset) -> VisualPreset {
        var copy = preset
        copy.id = UUID()
        copy.name += " Copy"
        presets.append(copy)
        saveUserPresets()
        return copy
    }

    func delete(_ preset: VisualPreset) {
        guard !isBuiltIn(preset) else { return }
        presets.removeAll { $0.id == preset.id }
        saveUserPresets()
    }
}
