import AVFoundation
import Foundation
import MetalKit
import ShaderTypes
import Synchronization
import XCTest
@testable import MyeKraken

final class AudioRingBufferTests: XCTestCase {
    func testOrderedWraparoundAndNewestDrop() {
        let ring = AudioRingBuffer(capacity: 4)
        [Float](arrayLiteral: 1, 2, 3).withUnsafeBufferPointer {
            ring.writeMono($0.baseAddress!, count: 3, sampleRate: 48_000, hostTime: 1)
        }
        [Float](arrayLiteral: 4, 5, 6).withUnsafeBufferPointer {
            ring.writeMono($0.baseAddress!, count: 3, sampleRate: 48_000, hostTime: 2)
        }
        XCTAssertEqual(ring.read(maxCount: 4), [1, 2, 3, 4])
        XCTAssertEqual(ring.droppedSamples, 2)
    }

    func testConcurrentProducerConsumerOverflowAndResetStress() {
        let ring = AudioRingBuffer(capacity: 256)
        let stopFlag = Atomic<Bool>(false)
        let readCount = Atomic<Int>(0)
        let nonFiniteCount = Atomic<Int>(0)

        let producerGroup = DispatchGroup()
        let consumerGroup = DispatchGroup()

        producerGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { producerGroup.leave() }
            var chunk = [Float](repeating: 0, count: 128)
            for iter in 0..<2_000 {
                for i in chunk.indices {
                    chunk[i] = sin(Float(iter * 128 + i) * 0.01)
                }
                let rate: Double = (iter % 500 == 250) ? 44_100 : 48_000
                chunk.withUnsafeBufferPointer {
                    ring.writeMono($0.baseAddress!, count: $0.count, sampleRate: rate, hostTime: UInt64(iter))
                }
                if iter % 400 == 200 {
                    ring.reset()
                }
            }
            stopFlag.store(true, ordering: .releasing)
        }

        consumerGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { consumerGroup.leave() }
            var out = [Float](repeating: 0, count: 96)
            while !stopFlag.load(ordering: .acquiring) || ring.availableCount > 0 {
                let n = out.withUnsafeMutableBufferPointer {
                    ring.read(into: $0.baseAddress!, maxCount: $0.count)
                }
                if n > 0 {
                    readCount.wrappingAdd(n, ordering: .relaxed)
                    for i in 0..<n where !out[i].isFinite {
                        nonFiniteCount.wrappingAdd(1, ordering: .relaxed)
                    }
                } else {
                    usleep(100)
                }
            }
        }

        XCTAssertEqual(producerGroup.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(consumerGroup.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(nonFiniteCount.load(ordering: .acquiring), 0)
        XCTAssertGreaterThan(readCount.load(ordering: .acquiring), 0)
    }
}

private final class TestAudioSource: AudioSource, @unchecked Sendable {
    let descriptor: AudioSourceDescriptor
    var handler: (@Sendable (AudioSourceEvent) -> Void)?

    init(_ name: String) {
        descriptor = .inputDevice(uid: name, name: name)
    }

    func start(
        sink: any RealtimeSampleSink,
        eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void
    ) async throws {
        handler = eventHandler
        if case let .inputDevice(uid, _) = descriptor, uid == "first" {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func stop() async {}

    func fail(_ message: String) {
        handler?(.stopped(errorDescription: message))
    }
}

final class AudioCoordinatorTests: XCTestCase {
    func testCurrentSourceLossFailsAndReplacementRuns() async {
        let first = TestAudioSource("first")
        let second = TestAudioSource("second")
        let coordinator = AudioCoordinator { descriptor in
            if case let .inputDevice(uid, _) = descriptor {
                return uid == "first" ? first : second
            }
            return nil
        }
        let sink = RealtimeAudioHub()
        await coordinator.select(.inputDevice(uid: "first", name: "First"), sink: sink)
        first.fail("lost")
        try? await Task.sleep(nanoseconds: 20_000_000)
        let failedStatus = await coordinator.status
        XCTAssertEqual(failedStatus, .failed(message: "lost"))

        await coordinator.select(.inputDevice(uid: "second", name: "Second"), sink: sink)
        let runningStatus = await coordinator.status
        XCTAssertEqual(runningStatus, .running)
    }

    func testStaleDelayedStartCannotEraseReplacement() async {
        let first = TestAudioSource("first")
        let second = TestAudioSource("second")
        let coordinator = AudioCoordinator { descriptor in
            if case let .inputDevice(uid, _) = descriptor {
                return uid == "first" ? first : second
            }
            return nil
        }
        let sink = RealtimeAudioHub()
        let stale = Task {
            await coordinator.select(.inputDevice(uid: "first", name: "First"), sink: sink)
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
        await coordinator.select(.inputDevice(uid: "second", name: "Second"), sink: sink)
        await stale.value
        let finalStatus = await coordinator.status
        XCTAssertEqual(finalStatus, .running)
    }
}

final class AudioDiscontinuityMetricTests: XCTestCase {
    func testRingReportsRateOverflowAndResetDiscontinuities() {
        let ring = AudioRingBuffer(capacity: 4)
        let samples = [Float](repeating: 1, count: 8)
        samples.withUnsafeBufferPointer {
            ring.writeMono($0.baseAddress!, count: 2, sampleRate: 48_000, hostTime: 10)
        }
        let initial = ring.analyzerDiscontinuitySequence
        samples.withUnsafeBufferPointer {
            ring.writeMono($0.baseAddress!, count: 1, sampleRate: 44_100, hostTime: 11)
        }
        XCTAssertGreaterThan(ring.analyzerDiscontinuitySequence, initial)
        samples.withUnsafeBufferPointer {
            ring.writeMono($0.baseAddress!, count: 8, sampleRate: 44_100, hostTime: 12)
        }
        XCTAssertGreaterThan(ring.droppedSamples, 0)
        XCTAssertGreaterThan(ring.analyzerBacklog, 0)
        let beforeReset = ring.analyzerDiscontinuitySequence
        ring.reset()
        XCTAssertGreaterThan(ring.analyzerDiscontinuitySequence, beforeReset)
        XCTAssertEqual(ring.analyzerBacklog, 0)
    }
}

final class AnalyzerDiscontinuityTests: XCTestCase {
    func testResetClearsSnapshotWithoutResettingFeatureSequenceContract() {
        let analyzer = AudioAnalyzer()
        let signal = [Float](repeating: 1, count: 3_072)
        signal.withUnsafeBufferPointer { analyzer.append($0, sampleRate: 48_000, hostTime: 7) }
        let deadline = Date().addingTimeInterval(1)
        while analyzer.snapshots.copy().sequence == 0 && Date() < deadline { usleep(1_000) }
        XCTAssertGreaterThanOrEqual(analyzer.snapshots.copy().sequence, 1)
        analyzer.reset(discontinuitySequence: 9)
        let resetDeadline = Date().addingTimeInterval(1)
        while analyzer.snapshots.copy() != .zero && Date() < resetDeadline { usleep(1_000) }
        XCTAssertEqual(analyzer.snapshots.copy(), .zero)
    }
}

final class AnalyzerSourceStub: AudioAnalyzerSampleSource, @unchecked Sendable {
    let ring = AudioRingBuffer(capacity: 8_192)
    var analyzerDiscontinuitySequence: UInt64 { ring.analyzerDiscontinuitySequence }
    var analyzerSampleRate: Double { ring.analyzerSampleRate }
    var analyzerHostTime: UInt64 { ring.analyzerHostTime }
    var analyzerBacklog: Int { ring.analyzerBacklog }
    var analyzerDroppedSamples: UInt64 { ring.analyzerDroppedSamples }

    func readSamples(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        ring.readSamples(into: destination, maxCount: maxCount)
    }
}

final class AnalyzerSourceDiscontinuityTests: XCTestCase {
    func testRunningAnalyzerPublishesSourceMetricsAfterRateChangeAndStopsCleanly() {
        let source = AnalyzerSourceStub()
        let analyzer = AudioAnalyzer(source: source)
        analyzer.start()
        XCTAssertTrue(analyzer.isRunning)

        let first = [Float](repeating: 1, count: 2_048)
        first.withUnsafeBufferPointer {
            source.ring.writeMono($0.baseAddress!, count: $0.count, sampleRate: 48_000, hostTime: 99)
        }
        let deadline = Date().addingTimeInterval(1)
        while analyzer.latestMetrics().hostTime != 99 && Date() < deadline { usleep(1_000) }
        let prior = analyzer.snapshots.copy().sequence

        let second = [Float](repeating: 0.5, count: 4_096)
        second.withUnsafeBufferPointer {
            source.ring.writeMono($0.baseAddress!, count: $0.count, sampleRate: 44_100, hostTime: 123)
        }
        while analyzer.latestMetrics().sampleRate != 44_100 && Date() < deadline { usleep(1_000) }
        while analyzer.snapshots.copy().sequence <= prior && Date() < deadline { usleep(1_000) }
        XCTAssertGreaterThan(analyzer.snapshots.copy().sequence, prior)

        let metrics = analyzer.latestMetrics()
        XCTAssertEqual(metrics.sampleRate, 44_100)
        XCTAssertEqual(metrics.hostTime, 123)
        XCTAssertGreaterThan(metrics.latencySeconds, 0)
        XCTAssertGreaterThan(metrics.discontinuitySequence, 0)

        // Verify stop() actually terminates polling and unblocks workerQueue (no deadlock).
        analyzer.stop()
        XCTAssertFalse(analyzer.isRunning)
        // Allow any in-flight ingest chunk already on workerQueue to finish, then verify no further reads occur.
        usleep(15_000)
        let seqAtStop = analyzer.snapshots.copy().sequence
        first.withUnsafeBufferPointer {
            source.ring.writeMono($0.baseAddress!, count: $0.count, sampleRate: 48_000, hostTime: 200)
        }
        usleep(30_000)
        XCTAssertEqual(analyzer.snapshots.copy().sequence, seqAtStop, "Stopped analyzer must not consume further source samples")

        // Reset executed on workerQueue must complete promptly after stop().
        analyzer.reset(discontinuitySequence: 42)
        let resetDeadline = Date().addingTimeInterval(0.5)
        while analyzer.snapshots.copy() != .zero && Date() < resetDeadline { usleep(1_000) }
        XCTAssertEqual(analyzer.snapshots.copy(), .zero)

        // Rapid stop + start must not be killed by a stale delayed pollStep from the previous generation.
        analyzer.start()
        usleep(5_000)
        analyzer.stop()
        analyzer.start()
        usleep(20_000)
        XCTAssertTrue(analyzer.isRunning, "Restarted analyzer must remain running after stale pollStep fires")
        analyzer.stop()
    }
}

final class FileAudioSourceTests: XCTestCase {
    func testFileAudioSourceStartsWithoutHangingAndStopsCleanly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("myekraken-file-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appendingPathComponent("tone.wav")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800) else {
            XCTFail("Could not construct stereo PCM buffer")
            return
        }
        buffer.frameLength = 4_800
        if let channels = buffer.floatChannelData {
            for i in 0..<4_800 {
                channels[0][i] = sin(Float(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0)) * 0.5
                channels[1][i] = cos(Float(2.0 * Double.pi * 660.0 * Double(i) / 48_000.0)) * 0.5
            }
        }
        let audioFile = try AVAudioFile(forWriting: wavURL, settings: format.settings)
        try audioFile.write(from: buffer)

        let source = FileAudioSource(url: wavURL)
        let hub = RealtimeAudioHub(capacity: 32_768)
        let startBegin = Date()
        do {
            try await source.start(sink: hub, eventHandler: { _ in })
        } catch {
            throw XCTSkip("Audio output hardware unavailable in test host: \(error.localizedDescription)")
        }
        let elapsed = Date().timeIntervalSince(startBegin)
        XCTAssertLessThan(elapsed, 1.5, "FileAudioSource.start() must not hang waiting for file completion")

        let deadline = Date().addingTimeInterval(1.0)
        while hub.analysisRing.availableCount == 0 && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThan(hub.analysisRing.availableCount, 0, "FileAudioSource must deliver PCM samples to the hub")
        await source.stop()
    }
}

final class RealtimeAudioHubTests: XCTestCase {
    func testMonoDuplicationAndSplitAssembly() {
        let hub = RealtimeAudioHub(capacity: 1024)
        let first = Array(repeating: Float(0.25), count: 100)
        first.withUnsafeBufferPointer {
            hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: 100, sampleRate: 48_000, hostTime: 1)
        }
        let second = Array(repeating: Float(0.5), count: 220)
        second.withUnsafeBufferPointer {
            hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: 220, sampleRate: 48_000, hostTime: 2)
        }
        let frame = hub.waveforms.copy()
        XCTAssertEqual(frame.sequence, 1)
        XCTAssertEqual(frame.leftSample(at: 0), 0.25)
        XCTAssertEqual(frame.leftSample(at: 99), 0.25)
        XCTAssertEqual(frame.leftSample(at: 100), 0.5)
        XCTAssertEqual(frame.rightSample(at: 0), 0.25)
        XCTAssertEqual(frame.rightSample(at: 99), 0.25)
        XCTAssertEqual(frame.rightSample(at: 100), 0.5)
        XCTAssertEqual(hub.analysisRing.read(maxCount: 2), [0.25, 0.25])
    }

    func testStereoPreservationAndNonFiniteClamp() {
        let hub = RealtimeAudioHub(capacity: 1024)
        var left = Array(repeating: Float(0), count: 320)
        var right = Array(repeating: Float(0), count: 320)
        left[0] = .infinity
        right[1] = .nan
        left[2] = 0.2
        right[2] = 0.8
        left.withUnsafeBufferPointer { lp in
            right.withUnsafeBufferPointer { rp in
                hub.writeStereo(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 320, sampleRate: 44_100, hostTime: 3)
            }
        }
        let frame = hub.waveforms.copy()
        XCTAssertEqual(frame.leftSample(at: 0), 0)
        XCTAssertEqual(frame.rightSample(at: 1), 0)
        XCTAssertEqual(frame.leftSample(at: 2), 0.2)
        XCTAssertEqual(frame.rightSample(at: 2), 0.8)
        XCTAssertEqual(hub.analysisRing.read(maxCount: 3), [0, 0, 0.5])
    }

    func testOversizedCallbackPublishesEveryCompleteBlock() {
        let hub = RealtimeAudioHub(capacity: 2048)
        let samples = Array(repeating: Float(0.75), count: 700)
        samples.withUnsafeBufferPointer {
            hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: samples.count, sampleRate: 48_000, hostTime: 4)
        }
        XCTAssertEqual(hub.waveforms.copy().sequence, 2)
        let firstFrame = hub.waveforms.copy()
        XCTAssertEqual(firstFrame.leftSample(at: 0), 0.75, "first block start")
        XCTAssertEqual(firstFrame.leftSample(at: 59), 0.75, "first block sample 59")
        XCTAssertEqual(firstFrame.leftSample(at: 60), 0.75, "first block sample 60")

        let tail = Array(repeating: Float(0.9), count: 260)
        tail.withUnsafeBufferPointer {
            hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: tail.count, sampleRate: 48_000, hostTime: 5)
        }
        let frame = hub.waveforms.copy()
        XCTAssertEqual(frame.sequence, 3)
        XCTAssertEqual(frame.leftSample(at: 59), 0.75, "carried sample 59")
        XCTAssertEqual(frame.leftSample(at: 60), 0.9, "new sample 60")
    }

    func testResetDiscardsPartialWaveformBlockViaAtomicHandshake() {
        let hub = RealtimeAudioHub(capacity: 1024)
        let initialBlock = Array(repeating: Float(0.6), count: 320)
        initialBlock.withUnsafeBufferPointer {
            hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: 320, sampleRate: 48_000, hostTime: 1)
        }
        XCTAssertEqual(hub.waveforms.copy().leftSample(at: 0), 0.6)

        let partial = Array(repeating: Float(0.25), count: 200)
        partial.withUnsafeBufferPointer {
            hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: 200, sampleRate: 48_000, hostTime: 1)
        }
        hub.reset()
        let cleared = hub.waveforms.copy()
        XCTAssertEqual(cleared.sequence, 0, "reset() must invalidate previously published loud waveforms")
        XCTAssertEqual(cleared.leftSample(at: 0), 0)

        let fresh = Array(repeating: Float(0.8), count: 320)
        fresh.withUnsafeBufferPointer {
            hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: 320, sampleRate: 48_000, hostTime: 2)
        }
        let frame = hub.waveforms.copy()
        XCTAssertEqual(frame.sequence, 2)
        XCTAssertEqual(frame.leftSample(at: 0), 0.8)
        XCTAssertEqual(frame.leftSample(at: 319), 0.8)
    }
}

final class AutomaticSelectionControllerTests: XCTestCase {
    func testExpiryBeatDebounceAndLock() {
        var controller = AutomaticSelectionController()
        var seed: UInt64 = 7
        let quiet = AudioFeatureFrame(rms: 0, transient: 0)
        XCTAssertFalse(controller.update(frame: 0, features: quiet, locked: true, seed: &seed))
        XCTAssertTrue(controller.update(frame: 200, features: quiet, locked: false, seed: &seed))
        var beat = quiet
        beat.transient = 0.7
        XCTAssertFalse(controller.update(frame: 201, features: beat, locked: false, seed: &seed))
        XCTAssertFalse(controller.update(frame: 202, features: beat, locked: false, seed: &seed))
    }
}

final class AudioAnalyzerTests: XCTestCase {
    private func waitForFrame(_ analyzer: AudioAnalyzer) -> AudioFeatureFrame {
        let deadline = Date().addingTimeInterval(1)
        while analyzer.snapshots.copy().sequence == 0 && Date() < deadline { usleep(1_000) }
        return analyzer.snapshots.copy()
    }

    func testSilenceDecaysOverThreeSeconds() {
        let analyzer = AudioAnalyzer()
        let signal = [Float](repeating: 1, count: 3_072)
        signal.withUnsafeBufferPointer { analyzer.append($0, sampleRate: 48_000, hostTime: 1) }
        let initial = waitForFrame(analyzer)
        XCTAssertGreaterThan(initial.rms, 0)

        let silence = [Float](repeating: 0, count: 144_000)
        silence.withUnsafeBufferPointer { analyzer.append($0, sampleRate: 48_000, hostTime: 2) }
        let deadline = Date().addingTimeInterval(5)
        while analyzer.snapshots.copy().sequence < initial.sequence + 140 && Date() < deadline { usleep(1_000) }

        let final = analyzer.snapshots.copy()
        XCTAssertGreaterThanOrEqual(final.sequence, initial.sequence + 140)
        XCTAssertTrue(
            [final.rms, final.peak, final.bass, final.mid, final.treble, final.flux, final.transient]
                .allSatisfy { $0.isFinite && $0 < 0.05 }
        )
    }

    func testSineBandsAtBothCommonRates() {
        for rate in [44_100.0, 48_000.0] {
            for (frequency, band) in [(100.0, 0), (1_000.0, 1), (10_000.0, 2)] {
                let analyzer = AudioAnalyzer()
                var samples = [Float](repeating: 0, count: 4_096)
                for i in samples.indices {
                    samples[i] = sin(Float(2 * Double.pi * frequency * Double(i) / rate))
                }
                samples.withUnsafeBufferPointer { analyzer.append($0, sampleRate: rate, hostTime: 2) }
                let frame = waitForFrame(analyzer)
                if band == 0 {
                    XCTAssertGreaterThan(frame.bass, frame.mid)
                    XCTAssertGreaterThan(frame.bass, frame.treble)
                }
                if band == 1 {
                    XCTAssertGreaterThan(frame.mid, frame.bass)
                    XCTAssertGreaterThan(frame.mid, frame.treble)
                }
                if band == 2 {
                    XCTAssertGreaterThan(frame.treble, frame.bass)
                    XCTAssertGreaterThan(frame.treble, frame.mid)
                }
            }
        }
    }

    func testImpulseFluxAndClippingStayFinite() {
        let analyzer = AudioAnalyzer()
        var impulse = [Float](repeating: 0, count: 4_096)
        impulse[2_048] = 1
        impulse.withUnsafeBufferPointer { analyzer.append($0, sampleRate: 48_000, hostTime: 3) }
        let secondDeadline = Date().addingTimeInterval(1)
        while analyzer.snapshots.copy().sequence < 2 && Date() < secondDeadline { usleep(1_000) }
        let frame = analyzer.snapshots.copy()
        XCTAssertGreaterThan(frame.flux, 0)
        XCTAssertGreaterThan(frame.transient, 0)

        let clipped = [Float](repeating: 2, count: 4_096)
        let priorSequence = frame.sequence
        clipped.withUnsafeBufferPointer { analyzer.append($0, sampleRate: 48_000, hostTime: 4) }
        let clippedDeadline = Date().addingTimeInterval(1)
        while analyzer.snapshots.copy().sequence <= priorSequence && Date() < clippedDeadline { usleep(1_000) }
        let bounded = analyzer.snapshots.copy()
        XCTAssertTrue([bounded.rms, bounded.peak, bounded.flux, bounded.transient].allSatisfy { $0.isFinite && (0...1).contains($0) })
    }

    func testQuietRealisticAudioDrivesStrongSpectralBandsViaAGC() {
        let analyzer = AudioAnalyzer()
        let rate = 48_000.0
        var samples = [Float](repeating: 0, count: 6_144)
        // Simulate realistic -20 dBFS (~0.10 peak) multi-band music signal.
        for i in samples.indices {
            let t = Double(i) / rate
            let bass = sin(2.0 * Double.pi * 90.0 * t) * 0.045
            let mid = sin(2.0 * Double.pi * 1_100.0 * t) * 0.035
            let treble = sin(2.0 * Double.pi * 7_500.0 * t) * 0.020
            samples[i] = Float(bass + mid + treble)
        }
        samples.withUnsafeBufferPointer { analyzer.append($0, sampleRate: rate, hostTime: 5) }
        let deadline = Date().addingTimeInterval(1)
        while analyzer.snapshots.copy().sequence < 4 && Date() < deadline { usleep(1_000) }
        let frame = analyzer.snapshots.copy()
        XCTAssertGreaterThan(frame.rms, 0.30, "AGC should lift -20 dBFS audio RMS well above flat floor")
        XCTAssertGreaterThan(frame.bass, 0.25, "AGC + band energy should drive bass strongly on -20 dBFS audio")
        XCTAssertGreaterThan(frame.mid, 0.25, "AGC + band energy should drive mid strongly on -20 dBFS audio")
        XCTAssertGreaterThan(frame.treble, 0.25, "AGC + perceptual tilt should drive treble strongly on -20 dBFS audio")
        let maxSpectrumBar = (0..<32).map { frame.bands[$0] }.max() ?? 0
        XCTAssertGreaterThan(maxSpectrumBar, 0.50, "32-band spectrum bars should reach clearly visible height on -20 dBFS audio")
    }
}

final class PresetTests: XCTestCase {
    func testSchemaDeterminismLocksAndInvalidFutureVersion() throws {
        let preset = VisualPreset.fallback
        XCTAssertEqual(PresetRandomizer.mutate(preset, seed: 42), PresetRandomizer.mutate(preset, seed: 42))
        var locked = preset
        locked.lockedFields = Set(PresetField.allCases)
        XCTAssertEqual(locked, PresetRandomizer.mutate(locked, seed: 99))
        XCTAssertNoThrow(try preset.validated())
        XCTAssertEqual(PaletteLibrary.stops(.fire).count, 256)
        XCTAssertThrowsError(try JSONDecoder().decode(VisualPreset.self, from: Data("{\"schemaVersion\":99}".utf8)))
    }

    func testLegacyV1AndV2PresetMigrationToV3() throws {
        struct LegacyCase {
            let version: Int
            let wave: String
            let feedback: String
            let display: String
            let table: String
            let expectedWave: WaveEffect
            let expectedFeedback: FeedbackEffect
            let expectedDisplay: DisplayTransform
            let expectedTable: MyeKraken.ColorTable
        }

        let cases: [LegacyCase] = [
            LegacyCase(version: 1, wave: "line", feedback: "flame", display: "normal", table: "linear", expectedWave: .waveform, expectedFeedback: .flameUp, expectedDisplay: .upwards, expectedTable: .identity),
            LegacyCase(version: 1, wave: "radial", feedback: "smear", display: "mirrorHorizontal", table: "bands", expectedWave: .lissajous, expectedFeedback: .flameSide, expectedDisplay: .horizontalSplitOut, expectedTable: .threshold),
            LegacyCase(version: 1, wave: "spark", feedback: "vortex", display: "mirrorQuad", table: "solarize", expectedWave: .lightning, expectedFeedback: .water, expectedDisplay: .kaleidoscope, expectedTable: .centerPeak),
            LegacyCase(version: 1, wave: "plasma", feedback: "diffuse", display: "kaleidoscope", table: "pulse", expectedWave: .waveform, expectedFeedback: .fade, expectedDisplay: .kaleidoscope90, expectedTable: .harmonicPulse),
            LegacyCase(version: 2, wave: "dotHS", feedback: "upSlow", display: "upwards", table: "absolute", expectedWave: .dots, expectedFeedback: .flameUp, expectedDisplay: .upwards, expectedTable: .centerValley),
            LegacyCase(version: 2, wave: "lineVW", feedback: "rightFast", display: "downwards", table: "absoluteInverse", expectedWave: .waveform, expectedFeedback: .flameSide, expectedDisplay: .downwards, expectedTable: .centerPeak),
            LegacyCase(version: 2, wave: "zaphTest", feedback: "zzz", display: "kaleidoscope90", table: "pulseAbsolute", expectedWave: .waveform, expectedFeedback: .rippleShear, expectedDisplay: .kaleidoscope90, expectedTable: .harmonicPulse),
            LegacyCase(version: 2, wave: "walking", feedback: "leftSubtle", display: "rotate90Mirror", table: "lowRangeAbsolute", expectedWave: .scanSweep, expectedFeedback: .flameSide, expectedDisplay: .rotate90Mirror, expectedTable: .centerValley),
            LegacyCase(version: 2, wave: "zippy2", feedback: "waterSubtle", display: "horizontalSplitIn", table: "lowRangeInverse", expectedWave: .zippy, expectedFeedback: .water, expectedDisplay: .horizontalSplitIn, expectedTable: .centerPeak),
            LegacyCase(version: 2, wave: "lineagePyro", feedback: "skyline", display: "upwards", table: "inverse", expectedWave: .pyro, expectedFeedback: .skyline, expectedDisplay: .upwards, expectedTable: .inverse),
            LegacyCase(version: 2, wave: "lineageWarp", feedback: "weird", display: "upwards", table: "identity", expectedWave: .warp, expectedFeedback: .weird, expectedDisplay: .upwards, expectedTable: .identity),
            LegacyCase(version: 2, wave: "lineageSpiral", feedback: "fade", display: "upwards", table: "threshold", expectedWave: .spiral, expectedFeedback: .fade, expectedDisplay: .upwards, expectedTable: .threshold)
        ]

        let decoder = JSONDecoder()
        for item in cases {
            let json = """
            {
                "schemaVersion": \(item.version),
                "id": "\(UUID().uuidString)",
                "name": "Legacy Test",
                "waveEffect": "\(item.wave)",
                "feedbackEffect": "\(item.feedback)",
                "displayTransform": "\(item.display)",
                "colorTable": "\(item.table)",
                "palette": "fire"
            }
            """
            let decoded = try decoder.decode(VisualPreset.self, from: Data(json.utf8))
            XCTAssertEqual(decoded.schemaVersion, VisualPreset.currentSchemaVersion)
            XCTAssertEqual(decoded.waveEffect, item.expectedWave, "wave \(item.wave)")
            XCTAssertEqual(decoded.feedbackEffect, item.expectedFeedback, "feedback \(item.feedback)")
            XCTAssertEqual(decoded.displayTransform, item.expectedDisplay, "display \(item.display)")
            XCTAssertEqual(decoded.colorTable, item.expectedTable, "table \(item.table)")
            XCTAssertEqual(decoded.translationMap, .none)
            XCTAssertFalse(decoded.paletteModulation)
        }
    }

    @MainActor
    func testPresetStoreSaveLoadDuplicateDeleteAndBuiltInProtection() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("myekraken-presets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(directory: tempDir)
        let builtInCount = VisualPreset.builtIns.count
        XCTAssertEqual(store.presets.count, builtInCount)

        // Built-ins cannot be deleted.
        let builtIn = VisualPreset.builtIns[0]
        XCTAssertTrue(store.isBuiltIn(builtIn))
        store.delete(builtIn)
        XCTAssertEqual(store.presets.count, builtInCount)

        // Duplicating creates a user preset that persists across reload.
        var copy = store.duplicate(builtIn)
        XCTAssertFalse(store.isBuiltIn(copy))
        XCTAssertEqual(store.presets.count, builtInCount + 1)

        copy.name = "My Custom Plasma"
        copy.translationMap = .orbit
        copy.paletteModulation = true
        let saved = store.save(copy)
        XCTAssertEqual(saved.name, "My Custom Plasma")

        let reloaded = PresetStore(directory: tempDir)
        XCTAssertEqual(reloaded.presets.count, builtInCount + 1)
        let restored = reloaded.presets.first { $0.id == saved.id }
        XCTAssertEqual(restored?.name, "My Custom Plasma")
        XCTAssertEqual(restored?.translationMap, .orbit)
        XCTAssertEqual(restored?.paletteModulation, true)

        // Deleting the user preset removes it permanently.
        reloaded.delete(saved)
        XCTAssertEqual(reloaded.presets.count, builtInCount)
        let afterDelete = PresetStore(directory: tempDir)
        XCTAssertEqual(afterDelete.presets.count, builtInCount)
    }
}

final class EffectMappingTests: XCTestCase {
    func testRenderConfigurationUsesPresetWithoutBranching() {
        let configuration = VisualPreset.fallback.renderConfiguration
        XCTAssertTrue(configuration.parameters.intensity >= 0 && configuration.parameters.intensity <= 1)
        XCTAssertEqual(configuration.paletteStops.count, 256)
        XCTAssertEqual(configuration.intensityTableValues.count, 256)
    }

    func testSharedShaderTypesLayoutAlignment() {
        XCTAssertEqual(MemoryLayout<ShaderRenderUniforms>.stride % 8, 0)
        XCTAssertEqual(MemoryLayout<ShaderWaveformBuffer>.size, 640 * MemoryLayout<Float>.stride)
        XCTAssertEqual(MemoryLayout<ShaderWaveState>.stride % 16, 0)
    }
}

final class AudioRenderMappingTests: XCTestCase {
    func testRenderUniformsCarryMappedAudioAndPresetParameters() {
        var preset = VisualPreset.fallback
        var parameters = VisualParameters()
        parameters.intensity = 0.25
        parameters.warp = 0.5
        parameters.rotation = 0.75
        parameters.diffusion = 0.4
        parameters.decay = 0.9
        parameters.symmetry = 0.6
        var mapping = AudioMapping()
        mapping.rms = 0.5
        mapping.peak = 0.25
        mapping.bass = 0.75
        preset.parameters = parameters
        preset.audioMapping = mapping
        preset.translationMap = .orbit
        preset.paletteModulation = true

        let uniforms = AudioRenderMapping.uniforms(
            configuration: preset.renderConfiguration,
            frame: 1,
            features: AudioFeatureFrame(rms: 0.8, peak: 0.8, bass: 0.8)
        )
        XCTAssertEqual(uniforms.intensity, 0.25)
        XCTAssertEqual(uniforms.warp, 0.5)
        XCTAssertEqual(uniforms.rotation, 0.75)
        XCTAssertEqual(uniforms.diffusion, 0.4)
        XCTAssertEqual(uniforms.decay, 0.9)
        XCTAssertEqual(uniforms.symmetry, 0.6)
        XCTAssertEqual(uniforms.rms, 0.4)
        XCTAssertEqual(uniforms.peak, 0.2)
        XCTAssertEqual(uniforms.bass, 0.6)
        XCTAssertEqual(uniforms.translationID, TranslationMap.orbit.shaderID)
        XCTAssertEqual(uniforms.paletteModulation, 1)
        XCTAssertEqual(uniforms.centerX, 0.5)
        XCTAssertEqual(uniforms.centerY, 0.5)
        XCTAssertEqual(uniforms.audioInfluence, 1.0)

        preset.parameters.centerX = 0.2
        preset.parameters.centerY = 0.8
        preset.parameters.audioInfluence = 0.25
        let attenuated = AudioRenderMapping.uniforms(
            configuration: preset.renderConfiguration,
            frame: 2,
            features: AudioFeatureFrame(rms: 0.8, peak: 0.8, bass: 0.8)
        )
        XCTAssertEqual(attenuated.centerX, 0.2, accuracy: 0.0001)
        XCTAssertEqual(attenuated.centerY, 0.8, accuracy: 0.0001)
        XCTAssertEqual(attenuated.audioInfluence, 0.25, accuracy: 0.0001)
        XCTAssertEqual(attenuated.rms, 0.1, accuracy: 0.0001)
        XCTAssertEqual(attenuated.bass, 0.15, accuracy: 0.0001)
    }
}
