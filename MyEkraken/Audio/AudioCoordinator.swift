import Foundation

public enum AudioSourceDescriptor: Codable, Hashable, Sendable {
    case inputDevice(uid: String, name: String)
    case systemAudio(displayUUID: String)
    case application(bundleIdentifier: String, name: String)
    case file(bookmarkID: UUID, displayName: String)
    private enum Kind: String, Codable { case inputDevice, systemAudio, application, file }
    private enum CodingKeys: String, CodingKey { case kind, uid, name, displayUUID, bundleIdentifier, bookmarkID, displayName }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .inputDevice(uid, name): try c.encode(Kind.inputDevice, forKey: .kind); try c.encode(uid, forKey: .uid); try c.encode(name, forKey: .name)
        case let .systemAudio(id): try c.encode(Kind.systemAudio, forKey: .kind); try c.encode(id, forKey: .displayUUID)
        case let .application(id, name): try c.encode(Kind.application, forKey: .kind); try c.encode(id, forKey: .bundleIdentifier); try c.encode(name, forKey: .name)
        case let .file(id, name): try c.encode(Kind.file, forKey: .kind); try c.encode(id, forKey: .bookmarkID); try c.encode(name, forKey: .displayName)
        }
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .inputDevice: self = .inputDevice(uid: try c.decode(String.self, forKey: .uid), name: try c.decode(String.self, forKey: .name))
        case .systemAudio: self = .systemAudio(displayUUID: try c.decode(String.self, forKey: .displayUUID))
        case .application: self = .application(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier), name: try c.decode(String.self, forKey: .name))
        case .file: self = .file(bookmarkID: try c.decode(UUID.self, forKey: .bookmarkID), displayName: try c.decode(String.self, forKey: .displayName))
        }
    }
}

public enum AppStatus: Equatable, Sendable { case idle, requestingPermission, running, failed(message: String) }
public enum AudioDiscontinuityReason: Sendable, Equatable { case sourceChanged, sampleRateChanged, bufferOverflow, sourceLost(message: String) }
public enum AudioSourceEvent: Sendable, Equatable { case stopped(errorDescription: String) }
public enum AudioSourceError: LocalizedError, Sendable {
    case unavailable(String), permissionDenied(String), unsupported(String), failed(String)
    public var errorDescription: String? { switch self { case let .unavailable(s), let .permissionDenied(s), let .unsupported(s), let .failed(s): s } }
}
public protocol AudioSource: AnyObject, Sendable { var descriptor: AudioSourceDescriptor { get }; func start(sink: any RealtimeSampleSink, eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void) async throws; func stop() async }

public actor AudioCoordinator {
    public private(set) var status: AppStatus = .idle
    public private(set) var selected: AudioSourceDescriptor?
    private var source: (any AudioSource)?
    private var generation: UInt64 = 0
    private let factory: @Sendable (AudioSourceDescriptor) -> (any AudioSource)?
    private static let bookmarkStore = BookmarkStore()
    public init(factory: @escaping @Sendable (AudioSourceDescriptor) -> (any AudioSource)? = AudioCoordinator.makeSource) { self.factory = factory }
    public func select(_ descriptor: AudioSourceDescriptor, sink: any RealtimeSampleSink) async {
        generation &+= 1; let token = generation
        let old = source; source = nil; await old?.stop()
        (sink as? any AudioDiscontinuitySink)?.reset(reason: .sourceChanged)
        selected = descriptor; status = .requestingPermission
        guard let next = factory(descriptor) else { status = .failed(message: "Selected audio source unavailable. Refresh sources and try again."); return }
        source = next
        do {
            try await next.start(sink: sink, eventHandler: { [weak self] event in Task { await self?.handle(event, generation: token) } })
            guard token == generation, status == .requestingPermission else { await next.stop(); return }
            status = .running
        } catch { await next.stop(); guard token == generation else { return }; source = nil; status = .failed(message: error.localizedDescription) }
    }
    private func handle(_ event: AudioSourceEvent, generation token: UInt64) async {
        guard token == generation else { return }
        switch event {
        case let .stopped(errorDescription):
            let old = source; source = nil; await old?.stop(); status = .failed(message: errorDescription)
        }
    }
    public func stop() async { generation &+= 1; let old = source; source = nil; await old?.stop(); status = .idle }
    public static func makeSource(_ descriptor: AudioSourceDescriptor) -> (any AudioSource)? {
        switch descriptor {
        case let .inputDevice(uid, name): CoreAudioInputSource(uid: uid, name: name)
        case .systemAudio, .application: ScreenCaptureAudioSource(descriptor: descriptor)
        case let .file(id, name): FileAudioSource(bookmarkID: id, displayName: name, bookmarkData: bookmarkStore.data(for: id))
        }
    }
}

private final class BookmarkStore: @unchecked Sendable {
    private let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MyEkraken/bookmarks.json")
    private var values: [UUID: Data] = [:]
    init() { if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([UUID: Data].self, from: data) { values = decoded } }
    func data(for id: UUID) -> Data? { values[id] }
}
