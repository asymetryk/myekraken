import Foundation
import CoreAudio
import CoreGraphics
import ScreenCaptureKit

struct DiscoveredAudioSource: Identifiable {
    let id: String
    let descriptor: AudioSourceDescriptor
}

enum AudioSourceDiscovery {
    static func inputDevices() -> [DiscoveredAudioSource] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = Array(repeating: AudioDeviceID(0), count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = uid(id), let name = name(id), hasInput(id) else { return nil }
            return DiscoveredAudioSource(id: uid, descriptor: .inputDevice(uid: uid, name: name))
        }
    }

    static func systemAudioDisplays() async -> [DiscoveredAudioSource] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return [] }
        return content.displays.map { display in
            let id = display.displayID.description
            return DiscoveredAudioSource(id: "system-\(id)", descriptor: .systemAudio(displayUUID: id))
        }
     }
    private static func uid(_ id: AudioDeviceID) -> String? { stringProperty(id, selector: kAudioDevicePropertyDeviceUID) }
    private static func name(_ id: AudioDeviceID) -> String? { stringProperty(id, selector: kAudioObjectPropertyName) }
    private static func stringProperty(_ id: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeUnretainedValue() as String?
    }
    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementWildcard)
        var size = UInt32(0)
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }
}
