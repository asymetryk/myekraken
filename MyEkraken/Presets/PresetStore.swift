import Foundation

@MainActor
final class PresetStore: ObservableObject {
    @Published private(set) var presets: [VisualPreset] = []
    private let directory: URL
    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MyEkraken", isDirectory: true)) {
        self.directory = directory
        load()
    }
    func load() {
        presets = VisualPreset.builtIns
        let url = directory.appendingPathComponent("presets.json")
        guard let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([VisualPreset].self, from: data) else { return }
        presets += decoded.compactMap { try? $0.validated() }
    }
    func saveUserPresets() {
        let users = Array(presets.dropFirst(VisualPreset.builtIns.count))
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true); let data = try JSONEncoder().encode(users); let tmp = directory.appendingPathComponent("presets.tmp"); try data.write(to: tmp, options: .atomic); try? FileManager.default.removeItem(at: directory.appendingPathComponent("presets.json")); try FileManager.default.moveItem(at: tmp, to: directory.appendingPathComponent("presets.json")) } catch { }
    }
    func duplicate(_ preset: VisualPreset) { var copy = preset; copy.id = UUID(); copy.name += " Copy"; presets.append(copy); saveUserPresets() }
    func delete(_ preset: VisualPreset) { guard !VisualPreset.builtIns.contains(preset) else { return }; presets.removeAll { $0.id == preset.id }; saveUserPresets() }
}
