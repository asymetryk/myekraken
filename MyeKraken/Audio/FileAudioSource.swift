import AVFoundation
import Foundation
import os

public final class FileAudioSource: AudioSource, @unchecked Sendable {
    private struct LifecycleState: Sendable {
        var started = false
        var accessingSecurityScope = false
        var sink: (any RealtimeSampleSink)?
        var eventHandler: (@Sendable (AudioSourceEvent) -> Void)?
    }

    public let descriptor: AudioSourceDescriptor
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let state = OSAllocatedUnfairLock(initialState: LifecycleState())
    private var file: AVAudioFile?
    private let resolvedURL: URL?
    private let usesSecurityScope: Bool

    public init(bookmarkID: UUID, displayName: String, bookmarkData: Data? = nil) {
        descriptor = .file(bookmarkID: bookmarkID, displayName: displayName)
        if let bookmarkData {
            var stale = false
            resolvedURL = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            usesSecurityScope = true
        } else {
            resolvedURL = nil
            usesSecurityScope = false
        }
    }

    public init(url: URL, bookmarkID: UUID = UUID(), displayName: String? = nil) {
        descriptor = .file(bookmarkID: bookmarkID, displayName: displayName ?? url.lastPathComponent)
        resolvedURL = url
        usesSecurityScope = false
    }

    public convenience init(descriptor: AudioSourceDescriptor, bookmarkData: Data) {
        if case let .file(id, name) = descriptor {
            self.init(bookmarkID: id, displayName: name, bookmarkData: bookmarkData)
        } else {
            self.init(bookmarkID: UUID(), displayName: "Audio file", bookmarkData: bookmarkData)
        }
    }

    public func start(
        sink: any RealtimeSampleSink,
        eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void
    ) async throws {
        guard let url = resolvedURL else {
            throw AudioSourceError.unavailable(
                "Audio file bookmark is missing or stale. Select the file again."
            )
        }

        let didStartScope = usesSecurityScope ? url.startAccessingSecurityScopedResource() : false
        state.withLock {
            $0.accessingSecurityScope = didStartScope
            $0.eventHandler = eventHandler
            $0.sink = sink
        }

        var startedSuccessfully = false
        defer {
            if !startedSuccessfully {
                cleanupOnFailure(url: url)
            }
        }

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw AudioSourceError.unsupported(
                "Could not decode audio file '\(url.lastPathComponent)': \(error.localizedDescription)"
            )
        }

        let format = audioFile.processingFormat
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw AudioSourceError.unsupported("Audio file has no usable PCM format.")
        }

        self.file = audioFile
        if !engine.attachedNodes.contains(player) {
            engine.attach(player)
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)

        let outputFormat = engine.mainMixerNode.outputFormat(forBus: 0)
        guard outputFormat.channelCount > 0, outputFormat.sampleRate > 0 else {
            throw AudioSourceError.failed("Audio engine output mixer has no usable format.")
        }

        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: outputFormat) { [weak self] buffer, time in
            guard let self,
                  let currentSink = self.state.withLock({ $0.sink }),
                  let channels = buffer.floatChannelData else {
                return
            }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            let right = outputFormat.channelCount > 1 ? channels[1] : nil
            currentSink.writeStereo(
                left: channels[0],
                right: right,
                frameCount: count,
                sampleRate: outputFormat.sampleRate,
                hostTime: time.hostTime
            )
        }

        do {
            try engine.start()
            state.withLock { $0.started = true }
            scheduleLooping(audioFile)
            player.play()
            startedSuccessfully = true
        } catch {
            throw AudioSourceError.failed("Could not play audio file: \(error.localizedDescription)")
        }
    }

    public func stop() async {
        let shouldStop = state.withLock { state -> Bool in
            let active = state.started
            state.started = false
            state.sink = nil
            state.eventHandler = nil
            return active
        }

        if shouldStop || file != nil {
            player.stop()
            engine.stop()
            engine.mainMixerNode.removeTap(onBus: 0)
            if engine.attachedNodes.contains(player) {
                engine.detach(player)
            }
            file = nil
        }

        stopSecurityScopeIfNeeded()
    }

    private func scheduleLooping(_ audioFile: AVAudioFile) {
        player.scheduleFile(audioFile, at: nil) { [weak self] in
            guard let self else { return }
            let stillRunning = self.state.withLock { $0.started }
            guard stillRunning else { return }
            self.scheduleLooping(audioFile)
        }
    }

    private func cleanupOnFailure(url: URL) {
        player.stop()
        engine.stop()
        engine.mainMixerNode.removeTap(onBus: 0)
        if engine.attachedNodes.contains(player) {
            engine.detach(player)
        }
        file = nil
        state.withLock {
            $0.started = false
            $0.sink = nil
            $0.eventHandler = nil
        }
        stopSecurityScopeIfNeeded(url: url)
    }

    private func stopSecurityScopeIfNeeded(url: URL? = nil) {
        let shouldStopScope = state.withLock { state -> Bool in
            let wasAccessing = state.accessingSecurityScope
            state.accessingSecurityScope = false
            return wasAccessing
        }
        if shouldStopScope, let targetURL = url ?? resolvedURL {
            targetURL.stopAccessingSecurityScopedResource()
        }
    }
}
