import XCTest
import MetalKit
@testable import MyEkraken

final class AudioRingBufferTests: XCTestCase {
    func testOrderedWraparoundAndOldestDrop() {
        let ring = AudioRingBuffer(capacity: 4)
        [Float](arrayLiteral: 1, 2, 3).withUnsafeBufferPointer { ring.writeMono($0.baseAddress!, count: 3, sampleRate: 48_000, hostTime: 1) }
        [Float](arrayLiteral: 4, 5, 6).withUnsafeBufferPointer { ring.writeMono($0.baseAddress!, count: 3, sampleRate: 48_000, hostTime: 2) }
        XCTAssertEqual(ring.read(maxCount: 4), [3, 4, 5, 6])
        XCTAssertEqual(ring.droppedSamples, 2)
    }
}
private final class TestAudioSource: AudioSource, @unchecked Sendable {
    let descriptor: AudioSourceDescriptor
    var handler: (@Sendable (AudioSourceEvent) -> Void)?
    init(_ name: String) { descriptor = .inputDevice(uid: name, name: name) }
    func start(sink: any RealtimeSampleSink, eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void) async throws { handler = eventHandler; if case .inputDevice(let uid, _) = descriptor, uid == "first" { try await Task.sleep(nanoseconds: 50_000_000) } }
    func stop() async {}
    func fail(_ message: String) { handler?(.stopped(errorDescription: message)) }
}

final class AudioCoordinatorTests: XCTestCase {
    func testCurrentSourceLossFailsAndReplacementRuns() async {
        let first = TestAudioSource("first"); let second = TestAudioSource("second")
        let coordinator = AudioCoordinator { descriptor in
            if case let .inputDevice(uid, _) = descriptor { return uid == "first" ? first : second }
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
        let first = TestAudioSource("first"); let second = TestAudioSource("second")
        let coordinator = AudioCoordinator { descriptor in
            if case let .inputDevice(uid, _) = descriptor { return uid == "first" ? first : second }
            return nil
        }
        let sink = RealtimeAudioHub()
        let stale = Task { await coordinator.select(.inputDevice(uid: "first", name: "First"), sink: sink) }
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
        let samples = [Float](repeating: 1, count: 4)
        samples.withUnsafeBufferPointer { ring.writeMono($0.baseAddress!, count: 4, sampleRate: 48_000, hostTime: 10) }
        let initial = ring.analyzerDiscontinuitySequence
        samples.withUnsafeBufferPointer { ring.writeMono($0.baseAddress!, count: 1, sampleRate: 44_100, hostTime: 11) }
        XCTAssertGreaterThan(ring.analyzerDiscontinuitySequence, initial)
        samples.withUnsafeBufferPointer { ring.writeMono($0.baseAddress!, count: 8, sampleRate: 44_100, hostTime: 12) }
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
        usleep(20_000)
        XCTAssertEqual(analyzer.snapshots.copy(), .zero)
    }
}
final class AnalyzerSourceStub: AudioAnalyzerSampleSource, @unchecked Sendable {
    let ring = AudioRingBuffer(capacity: 4096)
    var analyzerDiscontinuitySequence: UInt64 { ring.analyzerDiscontinuitySequence }
    var analyzerSampleRate: Double { ring.analyzerSampleRate }
    var analyzerHostTime: UInt64 { ring.analyzerHostTime }
    var analyzerBacklog: Int { ring.analyzerBacklog }
    var analyzerDroppedSamples: UInt64 { ring.analyzerDroppedSamples }
    func readSamples(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int { ring.readSamples(into: destination, maxCount: maxCount) }
}

final class AnalyzerSourceDiscontinuityTests: XCTestCase {
    func testRunningAnalyzerPublishesSourceMetricsAfterRateChange() {
        let source = AnalyzerSourceStub(); let analyzer = AudioAnalyzer(source: source); analyzer.start()
        let first = [Float](repeating: 1, count: 2_048)
        first.withUnsafeBufferPointer { source.ring.writeMono($0.baseAddress!, count: $0.count, sampleRate: 48_000, hostTime: 99) }
        let deadline = Date().addingTimeInterval(1)
        while analyzer.latestMetrics().hostTime != 99 && Date() < deadline { usleep(1_000) }
        let prior = analyzer.snapshots.copy().sequence
        let second = [Float](repeating: 0.5, count: 4_096)
        second.withUnsafeBufferPointer { source.ring.writeMono($0.baseAddress!, count: $0.count, sampleRate: 44_100, hostTime: 123) }
        while analyzer.latestMetrics().sampleRate != 44_100 && Date() < deadline { usleep(1_000) }
        while analyzer.snapshots.copy().sequence <= prior && Date() < deadline { usleep(1_000) }
        XCTAssertGreaterThan(analyzer.snapshots.copy().sequence, prior)
        let metrics = analyzer.latestMetrics()
        XCTAssertEqual(metrics.sampleRate, 44_100); XCTAssertEqual(metrics.hostTime, 123); XCTAssertGreaterThan(metrics.latencySeconds, 0); XCTAssertGreaterThan(metrics.discontinuitySequence, 0)
        analyzer.stop()
    }
}

final class RealtimeAudioHubTests: XCTestCase {
    func testMonoDuplicationAndSplitAssembly() {
        let hub = RealtimeAudioHub(capacity: 1024)
        let first = Array(repeating: Float(0.25), count: 100)
        first.withUnsafeBufferPointer { hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: 100, sampleRate: 48_000, hostTime: 1) }
        let second = Array(repeating: Float(0.5), count: 220)
        second.withUnsafeBufferPointer { hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: 220, sampleRate: 48_000, hostTime: 2) }
        let frame = hub.waveforms.copy()
        XCTAssertEqual(frame.sequence, 1); XCTAssertEqual(frame.left0[0], 0.25); XCTAssertEqual(frame.left6[3], 0.25); XCTAssertEqual(frame.left6[4], 0.5)
        XCTAssertEqual(frame.right0[0], 0.25); XCTAssertEqual(frame.right6[3], 0.25); XCTAssertEqual(frame.right6[4], 0.5)
        XCTAssertEqual(hub.analysisRing.read(maxCount: 2), [0.25, 0.25])
    }

    func testStereoPreservationAndNonFiniteClamp() {
        let hub = RealtimeAudioHub(capacity: 1024)
        var left = Array(repeating: Float(0), count: 320); var right = Array(repeating: Float(0), count: 320)
        left[0] = .infinity; right[1] = .nan; left[2] = 0.2; right[2] = 0.8
        left.withUnsafeBufferPointer { lp in right.withUnsafeBufferPointer { rp in hub.writeStereo(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 320, sampleRate: 44_100, hostTime: 3) } }
        let frame = hub.waveforms.copy()
        XCTAssertEqual(frame.left0[0], 0); XCTAssertEqual(frame.right0[1], 0); XCTAssertEqual(frame.left0[2], 0.2); XCTAssertEqual(frame.right0[2], 0.8)
        XCTAssertEqual(hub.analysisRing.read(maxCount: 3), [0, 0, 0.5])
    }

    func testOversizedCallbackPublishesEveryCompleteBlock() {
        let hub = RealtimeAudioHub(capacity: 2048)
        let samples = Array(repeating: Float(0.75), count: 700)
        samples.withUnsafeBufferPointer { hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: samples.count, sampleRate: 48_000, hostTime: 4) }
        XCTAssertEqual(hub.waveforms.copy().sequence, 2)
        let firstFrame = hub.waveforms.copy()
        XCTAssertEqual(firstFrame.left0[0], 0.75, "first block start")
        XCTAssertEqual(firstFrame.left3[11], 0.75, "first block sample 59")
        XCTAssertEqual(firstFrame.left3[12], 0.75, "first block sample 60")
        let tail = Array(repeating: Float(0.9), count: 260)
        tail.withUnsafeBufferPointer { hub.writeStereo(left: $0.baseAddress!, right: nil, frameCount: tail.count, sampleRate: 48_000, hostTime: 5) }
        let frame = hub.waveforms.copy()
        XCTAssertEqual(frame.sequence, 3)
        XCTAssertEqual(frame.left3[11], 0.75, "carried sample 59")
        XCTAssertEqual(frame.left3[12], 0.9, "new sample 60")
    }
}
final class AutomaticSelectionControllerTests: XCTestCase {
    func testExpiryBeatDebounceAndLock() {
        var controller = AutomaticSelectionController(); var seed: UInt64 = 7
        let quiet = AudioFeatureFrame(rms: 0, transient: 0)
        XCTAssertFalse(controller.update(frame: 0, features: quiet, locked: true, seed: &seed))
        XCTAssertTrue(controller.update(frame: 200, features: quiet, locked: false, seed: &seed))
        var beat = quiet; beat.transient = 0.7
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
        XCTAssertTrue([final.rms, final.peak, final.bass, final.mid, final.treble, final.flux, final.transient].allSatisfy { $0.isFinite && $0 < 0.05 })
    }

    func testSineBandsAtBothCommonRates() {
        for rate in [44_100.0, 48_000.0] {
            for (frequency, band) in [(100.0, 0), (1_000.0, 1), (10_000.0, 2)] {
                let analyzer = AudioAnalyzer()
                var samples = [Float](repeating: 0, count: 4_096)
                for i in samples.indices { samples[i] = sin(Float(2 * Double.pi * frequency * Double(i) / rate)) }
                samples.withUnsafeBufferPointer { analyzer.append($0, sampleRate: rate, hostTime: 2) }
                let frame = waitForFrame(analyzer)
                if band == 0 { XCTAssertGreaterThan(frame.bass, frame.mid); XCTAssertGreaterThan(frame.bass, frame.treble) }
                if band == 1 { XCTAssertGreaterThan(frame.mid, frame.bass); XCTAssertGreaterThan(frame.mid, frame.treble) }
                if band == 2 { XCTAssertGreaterThan(frame.treble, frame.bass); XCTAssertGreaterThan(frame.treble, frame.mid) }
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
        XCTAssertGreaterThan(frame.flux + frame.transient, 0)
        let clipped = [Float](repeating: 2, count: 4_096)
        let priorSequence = frame.sequence
        clipped.withUnsafeBufferPointer { analyzer.append($0, sampleRate: 48_000, hostTime: 4) }
        let clippedDeadline = Date().addingTimeInterval(1)
        while analyzer.snapshots.copy().sequence <= priorSequence && Date() < clippedDeadline { usleep(1_000) }
        let bounded = analyzer.snapshots.copy()
        XCTAssertTrue([bounded.rms, bounded.peak, bounded.flux, bounded.transient].allSatisfy { $0.isFinite && (0...1).contains($0) })
    }
}

final class PresetTests: XCTestCase {
    func testSchemaDeterminismLocksAndInvalidFutureVersion() throws {
        let preset = VisualPreset.fallback
        XCTAssertEqual(PresetRandomizer.mutate(preset, seed: 42), PresetRandomizer.mutate(preset, seed: 42))
        var locked = preset; locked.lockedFields = Set(PresetField.allCases)
        XCTAssertEqual(locked, PresetRandomizer.mutate(locked, seed: 99))
        XCTAssertNoThrow(try preset.validated())
        XCTAssertEqual(PaletteLibrary.stops(.fire).count, 256)
        XCTAssertThrowsError(try JSONDecoder().decode(VisualPreset.self, from: Data("{\"schemaVersion\":99}".utf8)))
    }
}

final class EffectMappingTests: XCTestCase {
    func testRenderConfigurationUsesPresetWithoutBranching() {
        let configuration = VisualPreset.fallback.renderConfiguration
        XCTAssertTrue(configuration.parameters.intensity >= 0 && configuration.parameters.intensity <= 1)
        XCTAssertEqual(configuration.paletteStops.count, 256)
    }
}
final class AudioRenderMappingTests: XCTestCase {
    func testAudioFeaturesChangeFiniteRenderUniforms() {
        let configuration = VisualPreset.fallback.renderConfiguration
        let quiet = AudioRenderMapping.uniforms(configuration: configuration, frame: 1, features: .zero)
        let loud = AudioRenderMapping.uniforms(configuration: configuration, frame: 1, features: AudioFeatureFrame(rms: 1, peak: 1, flux: 1, transient: 1))
        XCTAssertNotEqual(quiet.seed, loud.seed)
        XCTAssertNotEqual(quiet.warp, loud.warp)
        XCTAssertTrue([loud.seed, loud.warp, loud.diffusion, loud.decay].allSatisfy { $0.isFinite })
    }
}

final class MetalRendererTests: XCTestCase {
    private struct FeatureUniforms { var frame: UInt64; var seed: Float; var warp: Float; var diffusion: Float; var decay: Float; var audioLevel: Float }

    func testOffscreenFeedbackRemainsFiniteAcross120Frames() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal-capable host required for renderer integration tests")
        }
        guard let library = device.makeDefaultLibrary(),
              let feedback = library.makeFunction(name: "feedbackKernel"),
              let pipeline = try? device.makeComputePipelineState(function: feedback),
              let queue = device.makeCommandQueue() else {
            XCTFail("Metal renderer pipeline unavailable")
            return
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 64, height: 64, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let first = device.makeTexture(descriptor: descriptor), let second = device.makeTexture(descriptor: descriptor) else {
            XCTFail("Could not allocate offscreen textures")
            return
        }
        let textures = [first, second]
        let width = pipeline.threadExecutionWidth
        let threads = MTLSize(width: width, height: max(1, pipeline.maxTotalThreadsPerThreadgroup / width), depth: 1)
        func renderEnergy(audioLevel: Float) -> Float {
            let quiet = device.makeTexture(descriptor: descriptor)!
            let output = device.makeTexture(descriptor: descriptor)!
            let zeros = [UInt16](repeating: 0, count: 64 * 64 * 4)
            quiet.replace(region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: zeros, bytesPerRow: 64 * MemoryLayout<UInt16>.stride * 4)
            output.replace(region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: zeros, bytesPerRow: 64 * MemoryLayout<UInt16>.stride * 4)
            guard let commandBuffer = queue.makeCommandBuffer(), let encoder = commandBuffer.makeComputeCommandEncoder() else { return 0 }
            var uniforms = FeatureUniforms(frame: 1, seed: 1, warp: 0.4, diffusion: 0.2, decay: 0.98, audioLevel: audioLevel)
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(quiet, index: 0)
            encoder.setTexture(output, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<FeatureUniforms>.stride, index: 0)
            encoder.dispatchThreads(MTLSize(width: 64, height: 64, depth: 1), threadsPerThreadgroup: threads)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            var pixels = [UInt16](repeating: 0, count: 64 * 64 * 4)
            output.getBytes(&pixels, bytesPerRow: 64 * MemoryLayout<UInt16>.stride * 4, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
            let decoded = pixels.map { Float(Float16(bitPattern: $0)) }
            XCTAssertTrue(decoded.allSatisfy { $0.isFinite })
            return stride(from: 0, to: decoded.count, by: 4).reduce(0) { $0 + decoded[$1] + decoded[$1 + 1] + decoded[$1 + 2] }
        }
        let quietEnergy = renderEnergy(audioLevel: 0)
        let loudEnergy = renderEnergy(audioLevel: 1)
        XCTAssertGreaterThan(loudEnergy, quietEnergy * 2)
        var totalEnergy: Float = 0
        for frame in 0..<120 {
            guard let commandBuffer = queue.makeCommandBuffer(), let encoder = commandBuffer.makeComputeCommandEncoder() else {
                XCTFail("Could not create Metal command encoder")
                return
            }
            var uniforms = FeatureUniforms(frame: UInt64(frame), seed: 1, warp: 0.4, diffusion: 0.2, decay: 0.98, audioLevel: 1)
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(textures[frame & 1], index: 0)
            encoder.setTexture(textures[(frame & 1) ^ 1], index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<FeatureUniforms>.stride, index: 0)
            encoder.dispatchThreads(MTLSize(width: 64, height: 64, depth: 1), threadsPerThreadgroup: threads)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            var pixels = [UInt16](repeating: 0, count: 64 * 64 * 4)
            textures[(frame & 1) ^ 1].getBytes(&pixels, bytesPerRow: 64 * MemoryLayout<UInt16>.stride * 4, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
            let decoded = pixels.map { Float(Float16(bitPattern: $0)) }
            XCTAssertTrue(decoded.allSatisfy { $0.isFinite }, "Non-finite feedback pixel at frame \(frame)")
            totalEnergy += stride(from: 0, to: decoded.count, by: 4).reduce(0) { $0 + decoded[$1] + decoded[$1 + 1] + decoded[$1 + 2] }
        }
        XCTAssertGreaterThan(totalEnergy, 0)
        XCTAssertTrue(totalEnergy.isFinite)
    }
}
