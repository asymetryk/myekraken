import Foundation
import AVFoundation

public final class FileAudioSource: AudioSource, @unchecked Sendable {
    public let descriptor: AudioSourceDescriptor
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var file: AVAudioFile?
    private var sink: (any RealtimeSampleSink)?
    private var started = false
    private var securityURL: URL?

    public init(bookmarkID: UUID, displayName: String, bookmarkData: Data? = nil) {
        descriptor = .file(bookmarkID: bookmarkID, displayName: displayName)
        if let bookmarkData {
            var stale = false
            securityURL = try? URL(resolvingBookmarkData: bookmarkData, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        }
    }

    public convenience init(descriptor: AudioSourceDescriptor, bookmarkData: Data) {
        if case let .file(id, name) = descriptor { self.init(bookmarkID: id, displayName: name, bookmarkData: bookmarkData) }
        else { self.init(bookmarkID: UUID(), displayName: "Audio file", bookmarkData: bookmarkData) }
    }

    public func start(sink: any RealtimeSampleSink, eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void) async throws {
        guard let url = securityURL else { throw AudioSourceError.unavailable("Audio file bookmark is missing or stale. Select the file again.") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if !scoped { } }
        let audioFile: AVAudioFile
        do { audioFile = try AVAudioFile(forReading: url) }
        catch { throw AudioSourceError.unsupported("Could not decode audio file ‘\(url.lastPathComponent)’: \(error.localizedDescription)") }
        let format = audioFile.processingFormat
        guard format.channelCount > 0, format.sampleRate > 0 else { throw AudioSourceError.unsupported("Audio file has no usable PCM format.") }
        self.sink = sink; self.file = audioFile
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let outputFormat = engine.mainMixerNode.outputFormat(forBus: 0)
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: outputFormat) { [weak self] buffer, time in
            guard let self, let sink = self.sink, let channels = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            let right = outputFormat.channelCount > 1 ? channels[1] : nil
            sink.writeStereo(left: channels[0], right: right, frameCount: count, sampleRate: outputFormat.sampleRate, hostTime: time.hostTime)
        }
        do {
            try engine.start()
            await player.scheduleFile(audioFile, at: nil)
            player.play()
            started = true
        } catch {
            engine.mainMixerNode.removeTap(onBus: 0)
            engine.stop()
            if engine.attachedNodes.contains(player) { engine.detach(player) }
            self.sink = nil
            self.file = nil
            throw AudioSourceError.failed("Could not play audio file: \(error.localizedDescription)")
        }
    }

    public func stop() async {
        guard started || file != nil else { return }
        player.stop(); engine.stop()
        engine.mainMixerNode.removeTap(onBus: 0)
        if engine.attachedNodes.contains(player) { engine.detach(player) }
        sink = nil; file = nil; started = false
        if let securityURL { securityURL.stopAccessingSecurityScopedResource() }
    }
}
