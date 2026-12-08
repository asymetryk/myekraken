import AVFoundation
import CoreAudio
import Foundation
import os

public final class CoreAudioInputSource: AudioSource, @unchecked Sendable {
    private struct State: Sendable {
        var started = false
        var eventSent = false
        var eventHandler: (@Sendable (AudioSourceEvent) -> Void)?
    }

    public let descriptor: AudioSourceDescriptor
    private let engine = AVAudioEngine()
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let listenerQueue = DispatchQueue(label: "com.myekraken.core-audio-listener")
    private var listenerAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private var deviceListener: AudioObjectPropertyListenerBlock?

    public init(uid: String, name: String = "Input") {
        descriptor = .inputDevice(uid: uid, name: name)
    }

    public func start(
        sink: any RealtimeSampleSink,
        eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void
    ) async throws {
        state.withLock {
            $0.eventHandler = eventHandler
            $0.eventSent = false
        }

        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard allowed else {
            state.withLock { $0.eventHandler = nil }
            throw AudioSourceError.permissionDenied(
                "Microphone access denied. Enable MyeKraken in System Settings > Privacy & Security > Microphone."
            )
        }

        guard let deviceID = findDevice(uid: uid) else {
            state.withLock { $0.eventHandler = nil }
            throw AudioSourceError.unavailable(
                "Selected input device is unavailable or has no input stream. Refresh inputs; default hardware will not be substituted."
            )
        }

        let input = engine.inputNode
        guard let audioUnit = input.audioUnit else {
            state.withLock { $0.eventHandler = nil }
            throw AudioSourceError.failed("Selected input audio unit unavailable.")
        }

        var selectedDevice = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &selectedDevice,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            state.withLock { $0.eventHandler = nil }
            throw AudioSourceError.failed("Could not select input device (OSStatus \(status)).")
        }

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            state.withLock { $0.eventHandler = nil }
            throw AudioSourceError.unavailable("Selected input device has no usable audio format.")
        }

        input.installTap(onBus: 0, bufferSize: 512, format: format) { buffer, time in
            guard let data = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            let right = format.channelCount > 1 ? data[1] : nil
            sink.writeStereo(
                left: data[0],
                right: right,
                frameCount: count,
                sampleRate: format.sampleRate,
                hostTime: time.hostTime
            )
        }

        do {
            try engine.start()
            state.withLock { $0.started = true }
            installDeviceListener()
        } catch {
            input.removeTap(onBus: 0)
            removeDeviceListener()
            state.withLock {
                $0.started = false
                $0.eventHandler = nil
            }
            throw AudioSourceError.failed("Could not start selected input device: \(error.localizedDescription)")
        }
    }

    public func stop() async {
        removeDeviceListener()
        let wasStarted = state.withLock { state -> Bool in
            let active = state.started
            state.started = false
            state.eventHandler = nil
            return active
        }
        guard wasStarted else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
    }

    private func installDeviceListener() {
        listenerQueue.sync {
            guard deviceListener == nil else { return }
            let callback: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleDevicesChanged()
            }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &listenerAddress,
                listenerQueue,
                callback
            )
            if status == noErr {
                deviceListener = callback
            }
        }
    }

    private func removeDeviceListener() {
        listenerQueue.sync {
            guard let callback = deviceListener else { return }
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &listenerAddress,
                listenerQueue,
                callback
            )
            deviceListener = nil
        }
    }

    private func handleDevicesChanged() {
        guard findDevice(uid: uid) == nil else { return }
        let handler = state.withLock { state -> (@Sendable (AudioSourceEvent) -> Void)? in
            guard state.started, !state.eventSent else { return nil }
            state.eventSent = true
            return state.eventHandler
        }
        guard let handler else { return }
        handler(.stopped(errorDescription: "Selected input device was disconnected."))
        Task { await self.stop() }
    }

    private var uid: String {
        if case let .inputDevice(uid, _) = descriptor { return uid }
        return ""
    }

    private func findDevice(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr else {
            return nil
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.stride
        var ids = Array(repeating: AudioDeviceID(0), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &ids
        ) == noErr else {
            return nil
        }

        for id in ids where deviceUID(id) == uid {
            var inputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementWildcard
            )
            var inputSize = UInt32(0)
            guard AudioObjectGetPropertyDataSize(id, &inputAddress, 0, nil, &inputSize) == noErr,
                  inputSize > 0 else {
                return nil
            }
            return id
        }
        return nil
    }

    private func deviceUID(_ id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value?.takeRetainedValue() as String?
    }
}
