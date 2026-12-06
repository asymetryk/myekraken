import Foundation
import AVFoundation
import CoreAudio

public final class CoreAudioInputSource: AudioSource, @unchecked Sendable {
    public let descriptor: AudioSourceDescriptor
    private let engine = AVAudioEngine()
    private var started = false
    private var eventHandler: (@Sendable (AudioSourceEvent) -> Void)?
    private var listenerAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var listenerInstalled = false
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private let listenerQueue = DispatchQueue(label: "com.myekraken.core-audio-listener")
    private var eventSent = false

    public init(uid: String, name: String = "Input") { descriptor = .inputDevice(uid: uid, name: name) }

    public func start(sink: any RealtimeSampleSink, eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void) async throws {
        self.eventHandler = eventHandler; eventSent = false
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard allowed else { throw AudioSourceError.permissionDenied("Microphone access denied. Enable MyEkraken in System Settings > Privacy & Security > Microphone.") }
        guard let deviceID = findDevice(uid: uid) else { throw AudioSourceError.unavailable("Selected input device is unavailable or has no input stream. Refresh inputs; default hardware will not be substituted.") }
        let input = engine.inputNode
        guard let audioUnit = input.audioUnit else { throw AudioSourceError.failed("Selected input audio unit unavailable.") }
        var selectedDevice = deviceID
        let status = AudioUnitSetProperty(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &selectedDevice, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw AudioSourceError.failed("Could not select input device (OSStatus \(status)).") }
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioSourceError.unavailable("Selected input device has no usable audio format.") }
        input.installTap(onBus: 0, bufferSize: 512, format: format) { buffer, time in
            guard let data = buffer.floatChannelData else { return }
            let right = format.channelCount > 1 ? data[1] : nil
            sink.writeStereo(left: data[0], right: right, frameCount: Int(buffer.frameLength), sampleRate: format.sampleRate, hostTime: time.hostTime)
        }
        do { try engine.start(); started = true; installDeviceListener() }
        catch { input.removeTap(onBus: 0); removeDeviceListener(); throw AudioSourceError.failed("Could not start selected input device: \(error.localizedDescription)") }
    }

    public func stop() async {
        removeDeviceListener()
        guard started else { eventHandler = nil; return }
        engine.stop(); engine.inputNode.removeTap(onBus: 0); started = false; eventHandler = nil
    }

    private func installDeviceListener() {
        guard deviceListener == nil else { return }
        let callback: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.listenerQueue.async { [weak self] in
                guard let self, self.started, self.findDevice(uid: self.uid) == nil, !self.eventSent else { return }
                self.eventSent = true
                self.eventHandler?(.stopped(errorDescription: "Selected input device was disconnected."))
                Task { await self.stop() }
            }
        }
        deviceListener = callback
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listenerAddress, nil, callback) == noErr else { deviceListener = nil; return }
        listenerInstalled = true
    }

    private func removeDeviceListener() {
        guard let callback = deviceListener else { return }
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listenerAddress, nil, callback)
        deviceListener = nil
        listenerInstalled = false
    }

    private var uid: String {
        if case let .inputDevice(uid, _) = descriptor { return uid }
        return ""
    }

    private func findDevice(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.stride
        var ids = Array(repeating: AudioDeviceID(0), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return nil }
        for id in ids where deviceUID(id) == uid {
            var inputAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementWildcard)
            var inputSize = UInt32(0)
            guard AudioObjectGetPropertyDataSize(id, &inputAddress, 0, nil, &inputSize) == noErr, inputSize > 0 else { return nil }
            return id
        }
        return nil
    }

    private func deviceUID(_ id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeUnretainedValue() as String?
    }
}
