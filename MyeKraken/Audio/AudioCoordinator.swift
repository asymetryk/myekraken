import Foundation
import os

public enum AudioSourceDescriptor: Codable, Hashable, Sendable {
    case inputDevice(uid: String, name: String)
    case systemAudio(displayUUID: String)
    case application(bundleIdentifier: String, name: String)
    case file(bookmarkID: UUID, displayName: String)

    private enum Kind: String, Codable {
        case inputDevice
        case systemAudio
        case application
        case file
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case uid
        case name
        case displayUUID
        case bundleIdentifier
        case bookmarkID
        case displayName
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .inputDevice(uid, name):
            try container.encode(Kind.inputDevice, forKey: .kind)
            try container.encode(uid, forKey: .uid)
            try container.encode(name, forKey: .name)
        case let .systemAudio(id):
            try container.encode(Kind.systemAudio, forKey: .kind)
            try container.encode(id, forKey: .displayUUID)
        case let .application(id, name):
            try container.encode(Kind.application, forKey: .kind)
            try container.encode(id, forKey: .bundleIdentifier)
            try container.encode(name, forKey: .name)
        case let .file(id, name):
            try container.encode(Kind.file, forKey: .kind)
            try container.encode(id, forKey: .bookmarkID)
            try container.encode(name, forKey: .displayName)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .inputDevice:
            self = .inputDevice(
                uid: try container.decode(String.self, forKey: .uid),
                name: try container.decode(String.self, forKey: .name)
            )
        case .systemAudio:
            self = .systemAudio(
                displayUUID: try container.decode(String.self, forKey: .displayUUID)
            )
        case .application:
            self = .application(
                bundleIdentifier: try container.decode(String.self, forKey: .bundleIdentifier),
                name: try container.decode(String.self, forKey: .name)
            )
        case .file:
            self = .file(
                bookmarkID: try container.decode(UUID.self, forKey: .bookmarkID),
                displayName: try container.decode(String.self, forKey: .displayName)
            )
        }
    }
}

public enum AppStatus: Equatable, Sendable {
    case idle
    case requestingPermission
    case running
    case failed(message: String)
}

public enum AudioDiscontinuityReason: Sendable, Equatable {
    case sourceChanged
    case sampleRateChanged
    case bufferOverflow
    case sourceLost(message: String)
}

public enum AudioSourceEvent: Sendable, Equatable {
    case stopped(errorDescription: String)
}

public enum AudioSourceError: LocalizedError, Sendable {
    case unavailable(String)
    case permissionDenied(String)
    case unsupported(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case let .unavailable(message),
             let .permissionDenied(message),
             let .unsupported(message),
             let .failed(message):
            return message
        }
    }
}

public protocol AudioSource: AnyObject, Sendable {
    var descriptor: AudioSourceDescriptor { get }
    func start(
        sink: any RealtimeSampleSink,
        eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void
    ) async throws
    func stop() async
}

public actor AudioCoordinator {
    public private(set) var status: AppStatus = .idle
    public private(set) var selected: AudioSourceDescriptor?

    private var source: (any AudioSource)?
    private var generation: UInt64 = 0
    private let factory: @Sendable (AudioSourceDescriptor) -> (any AudioSource)?
    private static let bookmarkStore = BookmarkStore()

    public init(
        factory: @escaping @Sendable (AudioSourceDescriptor) -> (any AudioSource)? = AudioCoordinator.makeSource
    ) {
        self.factory = factory
    }

    public func select(_ descriptor: AudioSourceDescriptor, sink: any RealtimeSampleSink) async {
        generation &+= 1
        let token = generation
        let old = source
        source = nil
        await old?.stop()
        guard token == generation else { return }
        (sink as? any AudioDiscontinuitySink)?.reset(reason: .sourceChanged)
        selected = descriptor
        status = .requestingPermission

        guard let next = factory(descriptor) else {
            status = .failed(message: "Selected audio source unavailable. Refresh sources and try again.")
            return
        }
        source = next

        do {
            try await next.start(
                sink: sink,
                eventHandler: { [weak self] event in
                    Task { await self?.handle(event, generation: token) }
                }
            )
            guard token == generation, status == .requestingPermission else {
                await next.stop()
                return
            }
            status = .running
        } catch {
            await next.stop()
            guard token == generation else { return }
            source = nil
            status = .failed(message: error.localizedDescription)
        }
    }

    private func handle(_ event: AudioSourceEvent, generation token: UInt64) async {
        guard token == generation else { return }
        switch event {
        case let .stopped(errorDescription):
            let old = source
            source = nil
            await old?.stop()
            guard token == generation else { return }
            status = .failed(message: errorDescription)
        }
    }

    public func stop() async {
        generation &+= 1
        let token = generation
        let old = source
        source = nil
        await old?.stop()
        guard token == generation else { return }
        status = .idle
    }

    public static func registerFile(url: URL) throws -> AudioSourceDescriptor {
        try bookmarkStore.store(url: url)
    }

    public static func registeredFileSources() -> [AudioSourceDescriptor] {
        bookmarkStore.allDescriptors()
    }

    public static func makeSource(_ descriptor: AudioSourceDescriptor) -> (any AudioSource)? {
        switch descriptor {
        case let .inputDevice(uid, name):
            return CoreAudioInputSource(uid: uid, name: name)
        case .systemAudio, .application:
            return ScreenCaptureAudioSource(descriptor: descriptor)
        case let .file(id, name):
            return FileAudioSource(bookmarkID: id, displayName: name, bookmarkData: bookmarkStore.data(for: id))
        }
    }
}

private struct StoredBookmark: Codable, Sendable {
    var displayName: String
    var data: Data
}

private final class BookmarkStore: Sendable {
    private let url: URL
    private let storage: OSAllocatedUnfairLock<[UUID: StoredBookmark]>

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let fileURL = appSupport.appendingPathComponent("MyeKraken/bookmarks.json")
        self.url = fileURL

        var initial: [UUID: StoredBookmark] = [:]
        if let rawData = try? Data(contentsOf: fileURL) {
            if let decoded = try? JSONDecoder().decode([UUID: StoredBookmark].self, from: rawData) {
                initial = decoded
            } else if let legacy = try? JSONDecoder().decode([UUID: Data].self, from: rawData) {
                for (id, data) in legacy {
                    var stale = false
                    let name = (try? URL(
                        resolvingBookmarkData: data,
                        options: [.withSecurityScope],
                        relativeTo: nil,
                        bookmarkDataIsStale: &stale
                    ).lastPathComponent) ?? "Audio File"
                    initial[id] = StoredBookmark(displayName: name, data: data)
                }
            }
        }
        self.storage = OSAllocatedUnfairLock(initialState: initial)
    }

    func data(for id: UUID) -> Data? {
        storage.withLock { $0[id]?.data }
    }

    func allDescriptors() -> [AudioSourceDescriptor] {
        storage.withLock { entries in
            entries
                .map { AudioSourceDescriptor.file(bookmarkID: $0.key, displayName: $0.value.displayName) }
                .sorted { lhs, rhs in
                    if case let .file(_, a) = lhs, case let .file(_, b) = rhs {
                        return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
                    }
                    return false
                }
        }
    }

    func store(url fileURL: URL) throws -> AudioSourceDescriptor {
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let bookmarkData: Data
        do {
            bookmarkData = try fileURL.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            bookmarkData = try fileURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        let id = UUID()
        let displayName = fileURL.lastPathComponent
        let snapshot = storage.withLock { entries -> [UUID: StoredBookmark] in
            entries[id] = StoredBookmark(displayName: displayName, data: bookmarkData)
            return entries
        }
        try persist(snapshot)
        return .file(bookmarkID: id, displayName: displayName)
    }

    private func persist(_ snapshot: [UUID: StoredBookmark]) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: .atomic)
    }
}
