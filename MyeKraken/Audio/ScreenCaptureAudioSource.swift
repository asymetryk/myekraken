import CoreAudio
import CoreGraphics
import CoreMedia
import Foundation
import os
import ScreenCaptureKit

public final class ScreenCaptureAudioSource: NSObject, AudioSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private static let scratchCapacity = 8192

    private struct State: Sendable {
        var sink: (any RealtimeSampleSink)?
        var eventHandler: (@Sendable (AudioSourceEvent) -> Void)?
        var eventSent = false
    }

    public let descriptor: AudioSourceDescriptor
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "com.myekraken.capture-audio", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let audioListStorage = UnsafeMutableRawPointer.allocate(
        byteCount: 16_384,
        alignment: MemoryLayout<AudioBufferList>.alignment
    )
    private let leftScratch = UnsafeMutablePointer<Float>.allocate(capacity: ScreenCaptureAudioSource.scratchCapacity)
    private let rightScratch = UnsafeMutablePointer<Float>.allocate(capacity: ScreenCaptureAudioSource.scratchCapacity)

    public init(descriptor: AudioSourceDescriptor) {
        self.descriptor = descriptor
        super.init()
    }

    deinit {
        audioListStorage.deallocate()
        leftScratch.deallocate()
        rightScratch.deallocate()
    }

    public func start(
        sink: any RealtimeSampleSink,
        eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void
    ) async throws {
        state.withLock {
            $0.sink = sink
            $0.eventHandler = eventHandler
            $0.eventSent = false
        }

        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            clearCallbacks()
            throw AudioSourceError.permissionDenied(
                "Screen & System Audio Recording access unavailable. Enable MyeKraken in System Settings > Privacy & Security > Screen & System Audio Recording."
            )
        }

        let filter: SCContentFilter
        switch descriptor {
        case let .systemAudio(id):
            guard let display = content.displays.first(where: { $0.displayID.description == id }) else {
                clearCallbacks()
                throw AudioSourceError.unavailable("Selected display unavailable. Refresh displays.")
            }
            filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        case let .application(bundleIdentifier, _):
            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleIdentifier }),
                  let display = content.displays.first else {
                clearCallbacks()
                throw AudioSourceError.unavailable("Selected application is no longer running. Refresh applications.")
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        default:
            clearCallbacks()
            throw AudioSourceError.unsupported("Invalid ScreenCaptureKit descriptor.")
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 2

        let captureStream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try captureStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try await captureStream.startCapture()
            stream = captureStream
        } catch {
            clearCallbacks()
            throw AudioSourceError.failed("Could not start system audio capture: \(error.localizedDescription)")
        }
    }

    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio,
              let sink = state.withLock({ $0.sink }),
              let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else {
            return
        }

        let isFloat32PCM = asbd.mFormatID == kAudioFormatLinearPCM &&
            (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 &&
            asbd.mBitsPerChannel == 32
        guard isFloat32PCM else {
            emitOnce("System audio format is not Float32 PCM.")
            Task { await self.stop() }
            return
        }

        var ablSize = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &ablSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        ) == noErr else {
            return
        }
        guard ablSize <= 16_384 else { return }

        let list = audioListStorage.assumingMemoryBound(to: AudioBufferList.self)
        var retained: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &ablSize,
            bufferListOut: list,
            bufferListSize: ablSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &retained
        ) == noErr else {
            return
        }

        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let totalFrames = Int(CMSampleBufferGetNumSamples(sampleBuffer))
        guard totalFrames > 0, buffers.count > 0 else { return }

        let hostTime = mach_absolute_time()
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        if isNonInterleaved {
            guard let leftBase = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
            let leftCapacity = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.stride
            var safeFrames = min(totalFrames, leftCapacity)

            let rightBase: UnsafePointer<Float>?
            if buffers.count > 1, let rightData = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                let rightCapacity = Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.stride
                safeFrames = min(safeFrames, rightCapacity)
                rightBase = UnsafePointer(rightData)
            } else {
                rightBase = nil
            }
            guard safeFrames > 0 else { return }

            var offset = 0
            while offset < safeFrames {
                let chunk = min(safeFrames - offset, Self.scratchCapacity)
                sink.writeStereo(
                    left: leftBase.advanced(by: offset),
                    right: rightBase?.advanced(by: offset),
                    frameCount: chunk,
                    sampleRate: asbd.mSampleRate,
                    hostTime: hostTime
                )
                offset += chunk
            }
        } else {
            guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let totalFloats = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.stride
            let safeFrames = min(totalFrames, totalFloats / channels)
            guard safeFrames > 0 else { return }

            var offset = 0
            while offset < safeFrames {
                let chunk = min(safeFrames - offset, Self.scratchCapacity)
                for i in 0..<chunk {
                    let frameIndex = (offset + i) * channels
                    let leftValue = data[frameIndex]
                    leftScratch[i] = leftValue
                    rightScratch[i] = channels > 1 ? data[frameIndex + 1] : leftValue
                }
                sink.writeStereo(
                    left: leftScratch,
                    right: channels > 1 ? rightScratch : nil,
                    frameCount: chunk,
                    sampleRate: asbd.mSampleRate,
                    hostTime: hostTime
                )
                offset += chunk
            }
        }
    }

    public func stop() async {
        clearCallbacks()
        guard let captureStream = stream else { return }
        stream = nil
        try? await captureStream.stopCapture()
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        emitOnce(error.localizedDescription)
        Task { await self.stop() }
    }

    private func clearCallbacks() {
        state.withLock {
            $0.sink = nil
            $0.eventHandler = nil
        }
    }

    private func emitOnce(_ message: String) {
        let handler = state.withLock { state -> (@Sendable (AudioSourceEvent) -> Void)? in
            guard !state.eventSent else { return nil }
            state.eventSent = true
            return state.eventHandler
        }
        handler?(.stopped(errorDescription: message))
    }
}
