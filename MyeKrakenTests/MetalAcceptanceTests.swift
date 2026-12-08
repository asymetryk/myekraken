import MetalKit
import ShaderTypes
import XCTest
@testable import MyeKraken

final class MetalAcceptanceTests: XCTestCase {
    private struct MetalHarness {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let translatePipeline: MTLComputePipelineState
        let feedbackPipeline: MTLComputePipelineState
        let wavePipeline: MTLComputePipelineState
        let presentPipeline: MTLComputePipelineState
        let width: Int
        let height: Int

        init(width: Int = 64, height: Int = 64) throws {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let library = device.makeDefaultLibrary(),
                  let queue = device.makeCommandQueue(),
                  let translate = library.makeFunction(name: "translateKernel"),
                  let feedback = library.makeFunction(name: "feedbackKernel"),
                  let wave = library.makeFunction(name: "waveKernel"),
                  let present = library.makeFunction(name: "presentKernel") else {
                throw XCTSkip("Metal-capable host required for GPU acceptance tests")
            }
            self.device = device
            self.queue = queue
            self.translatePipeline = try device.makeComputePipelineState(function: translate)
            self.feedbackPipeline = try device.makeComputePipelineState(function: feedback)
            self.wavePipeline = try device.makeComputePipelineState(function: wave)
            self.presentPipeline = try device.makeComputePipelineState(function: present)
            self.width = width
            self.height = height
        }

        func makeScalarTexture(fill: [Float]? = nil) -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float,
                width: width,
                height: height,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .shared
            let texture = device.makeTexture(descriptor: desc)!
            if let fill {
                let packed = fill.map { Float16($0).bitPattern }
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: packed,
                    bytesPerRow: width * MemoryLayout<UInt16>.stride
                )
            }
            return texture
        }

        func makeRGBATexture() -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: width,
                height: height,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .shared
            return device.makeTexture(descriptor: desc)!
        }

        func makeAsymmetricPattern() -> [Float] {
            var values = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let u = Float(x) / Float(width - 1)
                    let v = Float(y) / Float(height - 1)
                    let dx = u - 0.37
                    let dy = v - 0.63
                    let blob = exp(-(dx * dx + dy * dy) * 28.0)
                    let stripe = 0.35 * (0.5 + 0.5 * sin(u * 11.0 + v * 5.0))
                    let grad = 0.25 * u + 0.15 * (1.0 - v)
                    values[y * width + x] = min(1.0, max(0.0, blob * 0.75 + stripe * 0.35 + grad))
                }
            }
            return values
        }

        func makeWaveformBuffer() -> (StereoWaveformFrame, MTLBuffer) {
            var frame = StereoWaveformFrame(sampleRate: 48_000, hostTime: 1, sequence: 1, discontinuitySequence: 0)
            withUnsafeMutableBytes(of: &frame.buffer.left) { raw in
                let ptr = raw.assumingMemoryBound(to: Float.self)
                for i in 0..<StereoWaveformFrame.sampleCount {
                    let t = Float(i) / Float(StereoWaveformFrame.sampleCount)
                    ptr[i] = sin(t * 2.0 * Float.pi * 2.0) * 0.72 + sin(t * 2.0 * Float.pi * 7.0) * 0.18
                }
            }
            withUnsafeMutableBytes(of: &frame.buffer.right) { raw in
                let ptr = raw.assumingMemoryBound(to: Float.self)
                for i in 0..<StereoWaveformFrame.sampleCount {
                    let t = Float(i) / Float(StereoWaveformFrame.sampleCount)
                    ptr[i] = cos(t * 2.0 * Float.pi * 3.0) * 0.68 - sin(t * 2.0 * Float.pi * 5.0) * 0.20
                }
            }
            let buffer = device.makeBuffer(length: MemoryLayout<ShaderWaveformBuffer>.stride, options: .storageModeShared)!
            var copy = frame.buffer
            withUnsafeBytes(of: &copy) {
                buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: MemoryLayout<ShaderWaveformBuffer>.size)
            }
            return (frame, buffer)
        }

        func makeTableBuffer(_ table: MyeKraken.ColorTable) -> MTLBuffer {
            let values = IntensityTableLibrary.values(table)
            let buffer = device.makeBuffer(length: 256 * MemoryLayout<Float>.stride, options: .storageModeShared)!
            let ptr = buffer.contents().assumingMemoryBound(to: Float.self)
            for i in 0..<256 { ptr[i] = values[i] }
            return buffer
        }

        func makePaletteBuffer(_ palette: Palette) -> MTLBuffer {
            let stops = PaletteLibrary.stops(palette)
            let buffer = device.makeBuffer(length: 256 * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)!
            let ptr = buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self)
            for i in 0..<256 {
                ptr[i] = SIMD4(stops[i].red, stops[i].green, stops[i].blue, stops[i].alpha)
            }
            return buffer
        }

        func makeWaveStateBuffer(_ state: ShaderWaveState) -> MTLBuffer {
            let buffer = device.makeBuffer(length: MemoryLayout<ShaderWaveState>.stride, options: .storageModeShared)!
            var copy = state
            withUnsafeBytes(of: &copy) {
                buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: MemoryLayout<ShaderWaveState>.size)
            }
            return buffer
        }

        func dispatch(
            _ pipeline: MTLComputePipelineState,
            input: MTLTexture,
            output: MTLTexture,
            uniforms: inout RenderUniforms,
            buffer1: MTLBuffer? = nil,
            buffer2: MTLBuffer? = nil,
            buffer3: MTLBuffer? = nil
        ) {
            let cmd = queue.makeCommandBuffer()!
            let enc = cmd.makeComputeCommandEncoder()!
            enc.setComputePipelineState(pipeline)
            enc.setTexture(input, index: 0)
            enc.setTexture(output, index: 1)
            enc.setBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
            if let buffer1 { enc.setBuffer(buffer1, offset: 0, index: 1) }
            if let buffer2 { enc.setBuffer(buffer2, offset: 0, index: 2) }
            if let buffer3 { enc.setBuffer(buffer3, offset: 0, index: 3) }
            let tw = pipeline.threadExecutionWidth
            enc.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tw, height: max(1, pipeline.maxTotalThreadsPerThreadgroup / tw), depth: 1)
            )
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            XCTAssertNil(cmd.error)
        }

        func readScalar(_ texture: MTLTexture) -> [Float] {
            var raw = [UInt16](repeating: 0, count: width * height)
            texture.getBytes(
                &raw,
                bytesPerRow: width * MemoryLayout<UInt16>.stride,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0
            )
            return raw.map { Float(Float16(bitPattern: $0)) }
        }

        func readRGBA(_ texture: MTLTexture) -> [SIMD4<Float>] {
            var raw = [UInt16](repeating: 0, count: width * height * 4)
            texture.getBytes(
                &raw,
                bytesPerRow: width * MemoryLayout<UInt16>.stride * 4,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0
            )
            var result: [SIMD4<Float>] = []
            result.reserveCapacity(width * height)
            for i in stride(from: 0, to: raw.count, by: 4) {
                result.append(SIMD4(
                    Float(Float16(bitPattern: raw[i])),
                    Float(Float16(bitPattern: raw[i + 1])),
                    Float(Float16(bitPattern: raw[i + 2])),
                    Float(Float16(bitPattern: raw[i + 3]))
                ))
            }
            return result
        }

        func defaultUniforms(
            frame: UInt64 = 12,
            wave: WaveEffect = .waveform,
            feedback: FeedbackEffect = .flameUp,
            translation: TranslationMap = .none,
            display: DisplayTransform = .upwards,
            table: MyeKraken.ColorTable = .identity,
            palette: Palette = .fire,
            paletteModulation: Bool = false,
            overwriteSeeding: Bool = false,
            retroGrid: Bool = false,
            centerX: Float = 0.5,
            centerY: Float = 0.5,
            audioInfluence: Float = 1.0,
            speed: Float = 1.0
        ) -> RenderUniforms {
            var flags: UInt32 = 0
            if overwriteSeeding { flags |= UInt32(SHADER_FLAG_OVERWRITE_SEED) }
            if retroGrid { flags |= UInt32(SHADER_FLAG_RETRO_GRID) }
            return RenderUniforms(
                frame: frame,
                waveformSequence: 1,
                viewportWidth: UInt32(width),
                viewportHeight: UInt32(height),
                waveID: wave.shaderID,
                feedbackID: feedback.shaderID,
                translationID: translation.shaderID,
                displayID: display.shaderID,
                tableID: table.shaderID,
                paletteID: palette.shaderID,
                paletteModulation: paletteModulation ? 1 : 0,
                renderFlags: flags,
                intensity: 0.85,
                warp: 0.50,
                rotation: 0.50,
                diffusion: 0.35,
                decay: 0.90,
                symmetry: 0.0,
                rms: 0.55 * audioInfluence,
                peak: 0.72 * audioInfluence,
                bass: 0.60 * audioInfluence,
                mid: 0.52 * audioInfluence,
                treble: 0.48 * audioInfluence,
                flux: 0.50 * audioInfluence,
                transient: 0.68 * audioInfluence,
                centerX: centerX,
                centerY: centerY,
                audioInfluence: audioInfluence,
                speed: speed,
                simTime: Float(frame) * speed
            )
        }
    }

    private func meanAbsDiff(_ a: [Float], _ b: [Float]) -> Float {
        precondition(a.count == b.count)
        var sum: Float = 0
        for i in a.indices {
            sum += abs(a[i] - b[i])
        }
        return sum / Float(a.count)
    }

    private func meanAbsDiffRGBA(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>]) -> Float {
        precondition(a.count == b.count)
        var sum: Float = 0
        for i in a.indices {
            let d = abs(a[i] - b[i])
            sum += (d.x + d.y + d.z) / 3.0
        }
        return sum / Float(a.count)
    }

    func testAll10FeedbackEffectsAreFiniteAndPairwiseDistinct() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let seedPattern = harness.makeAsymmetricPattern()
        var outputs: [FeedbackEffect: [Float]] = [:]

        for mode in FeedbackEffect.allCases {
            let ping = harness.makeScalarTexture(fill: seedPattern)
            let pong = harness.makeScalarTexture(fill: [Float](repeating: 0, count: 64 * 64))
            let textures = [ping, pong]

            for frame in 0..<8 {
                var uniforms = harness.defaultUniforms(frame: UInt64(frame + 1), feedback: mode)
                harness.dispatch(
                    harness.feedbackPipeline,
                    input: textures[frame & 1],
                    output: textures[(frame & 1) ^ 1],
                    uniforms: &uniforms
                )
            }
            let pixels = harness.readScalar(textures[0])
            XCTAssertTrue(pixels.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.001 }, "Non-finite feedback output for \(mode)")
            XCTAssertGreaterThan(pixels.reduce(0, +), 0.1, "Feedback \(mode) vanished completely")
            outputs[mode] = pixels
        }

        let cases = FeedbackEffect.allCases
        for i in 0..<cases.count {
            for j in (i + 1)..<cases.count {
                let diff = meanAbsDiff(outputs[cases[i]]!, outputs[cases[j]]!)
                XCTAssertGreaterThan(diff, 0.002, "Feedback \(cases[i]) and \(cases[j]) are too similar (MAD=\(diff))")
            }
        }
    }

    func testAll12WaveEffectsAreFiniteNonEmptyAndPairwiseDistinct() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let (waveformFrame, waveformBuffer) = harness.makeWaveformBuffer()
        let tableBuffer = harness.makeTableBuffer(.identity)

        var sim = WaveSimulationState()
        let features = AudioFeatureFrame(
            sequence: 10,
            hostTime: 100,
            sampleRate: 48_000,
            rms: 0.60,
            peak: 0.80,
            bass: 0.65,
            mid: 0.55,
            treble: 0.50,
            flux: 0.58,
            transient: 0.72
        )
        let params = VisualParameters(intensity: 0.85, warp: 0.50, rotation: 0.50, diffusion: 0.35, decay: 0.90, symmetry: 0.0)
        for frame in 0..<24 {
            sim.step(frame: UInt64(frame), dt: 1.0 / 60.0, waveform: waveformFrame, features: features, parameters: params)
        }
        let stateBuffer = harness.makeWaveStateBuffer(sim.shaderState)

        let zeroInput = harness.makeScalarTexture(fill: [Float](repeating: 0, count: 64 * 64))
        let outputTex = harness.makeScalarTexture()
        var outputs: [WaveEffect: [Float]] = [:]

        for mode in WaveEffect.allCases {
            var uniforms = harness.defaultUniforms(frame: 24, wave: mode)
            harness.dispatch(
                harness.wavePipeline,
                input: zeroInput,
                output: outputTex,
                uniforms: &uniforms,
                buffer1: waveformBuffer,
                buffer2: tableBuffer,
                buffer3: stateBuffer
            )
            let pixels = harness.readScalar(outputTex)
            XCTAssertTrue(pixels.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.001 }, "Non-finite wave output for \(mode)")
            XCTAssertGreaterThan(pixels.reduce(0, +), 1.0, "Wave \(mode) produced empty frame")
            outputs[mode] = pixels
        }

        let cases = WaveEffect.allCases
        for i in 0..<cases.count {
            for j in (i + 1)..<cases.count {
                let diff = meanAbsDiff(outputs[cases[i]]!, outputs[cases[j]]!)
                XCTAssertGreaterThan(diff, 0.002, "Wave \(cases[i]) and \(cases[j]) are too similar (MAD=\(diff))")
            }
        }
    }

    func testAll7TranslationMapsArePairwiseDistinctAndNoneIsIdentity() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let pattern = harness.makeAsymmetricPattern()
        let source = harness.makeScalarTexture(fill: pattern)
        let dest = harness.makeScalarTexture()
        var outputs: [TranslationMap: [Float]] = [:]

        for mode in TranslationMap.allCases {
            var uniforms = harness.defaultUniforms(frame: 15, translation: mode)
            harness.dispatch(harness.translatePipeline, input: source, output: dest, uniforms: &uniforms)
            let pixels = harness.readScalar(dest)
            XCTAssertTrue(pixels.allSatisfy { $0.isFinite }, "Non-finite translation output for \(mode)")
            outputs[mode] = pixels
        }

        // Verify .none is exact identity
        let identityError = meanAbsDiff(outputs[.none]!, pattern)
        XCTAssertLessThan(identityError, 0.002, "TranslationMap.none must be identity (MAD=\(identityError))")

        let cases = TranslationMap.allCases
        for i in 0..<cases.count {
            for j in (i + 1)..<cases.count {
                let diff = meanAbsDiff(outputs[cases[i]]!, outputs[cases[j]]!)
                XCTAssertGreaterThan(diff, 0.001, "Translation \(cases[i]) and \(cases[j]) are too similar (MAD=\(diff))")
            }
        }
    }

    func testAll9DisplayTransformsArePairwiseDistinctAndCenteredSymmetric() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let pattern = harness.makeAsymmetricPattern()
        let source = harness.makeScalarTexture(fill: pattern)
        let outputTex = harness.makeRGBATexture()
        let fireBuffer = harness.makePaletteBuffer(.fire)
        var outputs: [DisplayTransform: [SIMD4<Float>]] = [:]

        for mode in DisplayTransform.allCases {
            var uniforms = harness.defaultUniforms(display: mode)
            harness.dispatch(harness.presentPipeline, input: source, output: outputTex, uniforms: &uniforms, buffer1: fireBuffer)
            let pixels = harness.readRGBA(outputTex)
            XCTAssertTrue(pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            outputs[mode] = pixels
        }

        // Pairwise distinct across all 8 display transforms
        let cases = DisplayTransform.allCases
        for i in 0..<cases.count {
            for j in (i + 1)..<cases.count {
                let diff = meanAbsDiffRGBA(outputs[cases[i]]!, outputs[cases[j]]!)
                XCTAssertGreaterThan(diff, 0.003, "Display \(cases[i]) and \(cases[j]) are too similar (MAD=\(diff))")
            }
        }

        // Verify horizontal mirror symmetry around center x = 0.5 for split modes and kaleidoscopes
        for symmetricMode in [DisplayTransform.horizontalSplitOut, .horizontalSplitIn, .kaleidoscope, .kaleidoscope90] {
            let img = outputs[symmetricMode]!
            var mirrorError: Float = 0
            for y in 0..<64 {
                for x in 0..<32 {
                    let left = img[y * 64 + x]
                    let right = img[y * 64 + (63 - x)]
                    let d = abs(left - right)
                    mirrorError += (d.x + d.y + d.z) / 3.0
                }
            }
            mirrorError /= Float(64 * 32)
            XCTAssertLessThan(mirrorError, 0.01, "Display \(symmetricMode) should be symmetric around center x=0.5")
        }

        // Verify vertical mirror symmetry for 4-way, 8-fold kaleidoscopes, and verticalSplitOut
        for verticalMode in [DisplayTransform.kaleidoscope, .kaleidoscope90, .verticalSplitOut] {
            let img = outputs[verticalMode]!
            var mirrorError: Float = 0
            for y in 0..<32 {
                for x in 0..<64 {
                    let top = img[y * 64 + x]
                    let bottom = img[(63 - y) * 64 + x]
                    let d = abs(top - bottom)
                    mirrorError += (d.x + d.y + d.z) / 3.0
                }
            }
            mirrorError /= Float(32 * 64)
            XCTAssertLessThan(mirrorError, 0.01, "Display \(verticalMode) should be symmetric around center y=0.5")
        }
    }

    func testAll6ColorTablesArePairwiseDistinctAndKeepEmptyBackgroundBlack() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let (_, waveformBuffer) = harness.makeWaveformBuffer()
        let stateBuffer = harness.makeWaveStateBuffer(WaveSimulationState().shaderState)
        let fireBuffer = harness.makePaletteBuffer(.fire)
        let zeroInput = harness.makeScalarTexture(fill: [Float](repeating: 0, count: 64 * 64))
        let waveOut = harness.makeScalarTexture()
        let rgbaOut = harness.makeRGBATexture()
        var outputs: [MyeKraken.ColorTable: [SIMD4<Float>]] = [:]

        for table in MyeKraken.ColorTable.allCases {
            let tableBuffer = harness.makeTableBuffer(table)
            var uniforms = harness.defaultUniforms(wave: .spikes, table: table)
            harness.dispatch(
                harness.wavePipeline,
                input: zeroInput,
                output: waveOut,
                uniforms: &uniforms,
                buffer1: waveformBuffer,
                buffer2: tableBuffer,
                buffer3: stateBuffer
            )
            harness.dispatch(
                harness.presentPipeline,
                input: waveOut,
                output: rgbaOut,
                uniforms: &uniforms,
                buffer1: fireBuffer
            )
            let pixels = harness.readRGBA(rgbaOut)
            outputs[table] = pixels

            // Top-left corner pixel (0, 0) is unseeded background and must stay pure black!
            let corner = pixels[0]
            XCTAssertEqual(corner.x, 0, accuracy: 0.001, "ColorTable \(table) flooded background red")
            XCTAssertEqual(corner.y, 0, accuracy: 0.001, "ColorTable \(table) flooded background green")
            XCTAssertEqual(corner.z, 0, accuracy: 0.001, "ColorTable \(table) flooded background blue")
        }

        let cases = MyeKraken.ColorTable.allCases
        for i in 0..<cases.count {
            for j in (i + 1)..<cases.count {
                let diff = meanAbsDiffRGBA(outputs[cases[i]]!, outputs[cases[j]]!)
                XCTAssertGreaterThan(diff, 0.001, "ColorTable \(cases[i]) and \(cases[j]) are too similar (MAD=\(diff))")
            }
        }
    }

    func testAll12PalettesHaveBlackZeroSmoothRampsPairwiseDistinctAndModulationPreservesBlack() throws {
        // 1. Validate index 0 is pure black; smooth palettes have smooth transitions while multi-band palettes stay finite.
        let bandedPalettes: Set<Palette> = [.metallic, .oilSlick]
        for palette in Palette.allCases {
            let stops = PaletteLibrary.stops(palette)
            XCTAssertEqual(stops.count, 256)
            XCTAssertEqual(stops[0], RGBAStop.black, "Palette \(palette) index 0 must be pure black")
            XCTAssertTrue(stops.allSatisfy {
                $0.red.isFinite && $0.green.isFinite && $0.blue.isFinite &&
                $0.red >= 0 && $0.red <= 1 && $0.green >= 0 && $0.green <= 1 && $0.blue >= 0 && $0.blue <= 1
            })

            if !bandedPalettes.contains(palette) {
                var maxStepDelta: Float = 0
                for i in 0..<255 {
                    let dr = abs(stops[i + 1].red - stops[i].red)
                    let dg = abs(stops[i + 1].green - stops[i].green)
                    let db = abs(stops[i + 1].blue - stops[i].blue)
                    maxStepDelta = max(maxStepDelta, max(dr, max(dg, db)))
                }
                XCTAssertLessThan(maxStepDelta, 0.08, "Palette \(palette) has a sharp discontinuity (maxStepDelta=\(maxStepDelta))")
            }
        }

        // 2. Render all 8 palettes through presentKernel on a gradient with black margin.
        let harness = try MetalHarness(width: 64, height: 64)
        var ramp = [Float](repeating: 0, count: 64 * 64)
        for y in 0..<64 {
            for x in 0..<64 {
                ramp[y * 64 + x] = (x < 4) ? 0.0 : Float(x - 4) / 59.0
            }
        }
        let source = harness.makeScalarTexture(fill: ramp)
        let outputTex = harness.makeRGBATexture()
        var outputs: [Palette: [SIMD4<Float>]] = [:]

        for palette in Palette.allCases {
            let paletteBuffer = harness.makePaletteBuffer(palette)
            var uniforms = harness.defaultUniforms(palette: palette, paletteModulation: false)
            harness.dispatch(harness.presentPipeline, input: source, output: outputTex, uniforms: &uniforms, buffer1: paletteBuffer)
            let pixels = harness.readRGBA(outputTex)
            outputs[palette] = pixels
            XCTAssertEqual(pixels[0].x, 0, accuracy: 0.001)
            XCTAssertEqual(pixels[0].y, 0, accuracy: 0.001)
            XCTAssertEqual(pixels[0].z, 0, accuracy: 0.001)
        }

        let cases = Palette.allCases
        for i in 0..<cases.count {
            for j in (i + 1)..<cases.count {
                let diff = meanAbsDiffRGBA(outputs[cases[i]]!, outputs[cases[j]]!)
                XCTAssertGreaterThan(diff, 0.02, "Palette \(cases[i]) and \(cases[j]) are too similar (MAD=\(diff))")
            }
        }

        // 3. Verify paletteModulation shifts colored pixels while keeping 0-intensity background pure black.
        let fireBuffer = harness.makePaletteBuffer(.fire)
        var modulatedUniforms = harness.defaultUniforms(frame: 40, palette: .fire, paletteModulation: true)
        harness.dispatch(harness.presentPipeline, input: source, output: outputTex, uniforms: &modulatedUniforms, buffer1: fireBuffer)
        let modulatedPixels = harness.readRGBA(outputTex)
        XCTAssertEqual(modulatedPixels[0].x, 0, accuracy: 0.001, "Palette modulation must preserve black background")
        XCTAssertEqual(modulatedPixels[0].y, 0, accuracy: 0.001)
        XCTAssertEqual(modulatedPixels[0].z, 0, accuracy: 0.001)
        XCTAssertGreaterThan(meanAbsDiffRGBA(outputs[.fire]!, modulatedPixels), 0.02)
    }

    func testOffscreenFeedbackRemainsFiniteAcross120Frames() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let ping = harness.makeScalarTexture(fill: [Float](repeating: 0.5, count: 64 * 64))
        let pong = harness.makeScalarTexture(fill: [Float](repeating: 0, count: 64 * 64))
        let textures = [ping, pong]
        var totalEnergy: Float = 0

        for frame in 0..<120 {
            let mode = FeedbackEffect.allCases[frame % FeedbackEffect.allCases.count]
            var uniforms = harness.defaultUniforms(frame: UInt64(frame), feedback: mode)
            harness.dispatch(
                harness.feedbackPipeline,
                input: textures[frame & 1],
                output: textures[(frame & 1) ^ 1],
                uniforms: &uniforms
            )
            let decoded = harness.readScalar(textures[(frame & 1) ^ 1])
            XCTAssertTrue(decoded.allSatisfy { $0.isFinite }, "Non-finite pixel at frame \(frame)")
            totalEnergy += decoded.reduce(0, +)
        }

        XCTAssertGreaterThan(totalEnergy, 0)
        XCTAssertTrue(totalEnergy.isFinite)
    }

    func testAttractorCenterOffsetAndAudioInfluenceVisiblyChangeShaderOutput() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let pattern = harness.makeAsymmetricPattern()
        let source = harness.makeScalarTexture(fill: pattern)
        let outA = harness.makeScalarTexture()
        let outB = harness.makeScalarTexture()

        // 1. Shifting centerX/centerY visibly moves the orbit translation attractor.
        var centered = harness.defaultUniforms(frame: 12, translation: .orbit, centerX: 0.5, centerY: 0.5)
        var shifted = harness.defaultUniforms(frame: 12, translation: .orbit, centerX: 0.25, centerY: 0.75)
        harness.dispatch(harness.translatePipeline, input: source, output: outA, uniforms: &centered)
        harness.dispatch(harness.translatePipeline, input: source, output: outB, uniforms: &shifted)
        XCTAssertGreaterThan(meanAbsDiff(harness.readScalar(outA), harness.readScalar(outB)), 0.005)

        // 2. Scaling audioInfluence from 1.0 down to 0.0 visibly reduces audio wave displacement.
        let (_, waveformBuffer) = harness.makeWaveformBuffer()
        let tableBuffer = harness.makeTableBuffer(.identity)
        let stateBuffer = harness.makeWaveStateBuffer(WaveSimulationState().shaderState)
        let zeroInput = harness.makeScalarTexture(fill: [Float](repeating: 0, count: 64 * 64))

        var fullAudio = harness.defaultUniforms(frame: 12, wave: .waveform, audioInfluence: 1.0)
        var zeroAudio = harness.defaultUniforms(frame: 12, wave: .waveform, audioInfluence: 0.0)
        harness.dispatch(harness.wavePipeline, input: zeroInput, output: outA, uniforms: &fullAudio, buffer1: waveformBuffer, buffer2: tableBuffer, buffer3: stateBuffer)
        harness.dispatch(harness.wavePipeline, input: zeroInput, output: outB, uniforms: &zeroAudio, buffer1: waveformBuffer, buffer2: tableBuffer, buffer3: stateBuffer)
        XCTAssertGreaterThan(meanAbsDiff(harness.readScalar(outA), harness.readScalar(outB)), 0.01)

        // 3. Slowing animation speed changes advection distance while staying finite.
        var slowFeedback = harness.defaultUniforms(frame: 12, feedback: .flameUp, speed: 0.25)
        var fastFeedback = harness.defaultUniforms(frame: 12, feedback: .flameUp, speed: 1.50)
        harness.dispatch(harness.feedbackPipeline, input: source, output: outA, uniforms: &slowFeedback)
        harness.dispatch(harness.feedbackPipeline, input: source, output: outB, uniforms: &fastFeedback)
        let slowPixels = harness.readScalar(outA)
        let fastPixels = harness.readScalar(outB)
        XCTAssertTrue(slowPixels.allSatisfy { $0.isFinite })
        XCTAssertTrue(fastPixels.allSatisfy { $0.isFinite })
        XCTAssertGreaterThan(meanAbsDiff(slowPixels, fastPixels), 0.005)
    }

    func testClassicOverwriteCarvingAndRetroGridAdvectionAndSampling() throws {
        let harness = try MetalHarness(width: 64, height: 64)
        let (_, waveformBuffer) = harness.makeWaveformBuffer()
        let inverseTable = harness.makeTableBuffer(.inverse)
        let stateBuffer = harness.makeWaveStateBuffer(WaveSimulationState().shaderState)
        let brightInput = harness.makeScalarTexture(fill: [Float](repeating: 0.95, count: 64 * 64))
        let additiveOut = harness.makeScalarTexture()
        let overwriteOut = harness.makeScalarTexture()

        // 1. Classic Overwrite carves darker spikes into a bright retained field.
        var addUniforms = harness.defaultUniforms(wave: .spikes, table: .inverse, overwriteSeeding: false)
        var overUniforms = harness.defaultUniforms(wave: .spikes, table: .inverse, overwriteSeeding: true)
        harness.dispatch(
            harness.wavePipeline,
            input: brightInput,
            output: additiveOut,
            uniforms: &addUniforms,
            buffer1: waveformBuffer,
            buffer2: inverseTable,
            buffer3: stateBuffer
        )
        harness.dispatch(
            harness.wavePipeline,
            input: brightInput,
            output: overwriteOut,
            uniforms: &overUniforms,
            buffer1: waveformBuffer,
            buffer2: inverseTable,
            buffer3: stateBuffer
        )
        XCTAssertGreaterThanOrEqual(harness.readScalar(additiveOut).min() ?? 1.0, 0.94)
        XCTAssertLessThan(harness.readScalar(overwriteOut).min() ?? 1.0, 0.70)

        // 2. Retro grid nearest-neighbor upscaling visibly differs from bilinear upscaling in presentKernel.
        let lowDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: 16,
            height: 16,
            mipmapped: false
        )
        lowDesc.usage = [.shaderRead, .shaderWrite]
        lowDesc.storageMode = .shared
        let lowRes = harness.device.makeTexture(descriptor: lowDesc)!
        var lowPixels = [UInt16](repeating: 0, count: 16 * 16)
        for y in 0..<16 {
            for x in 0..<16 {
                let v: Float = ((x + y) % 2 == 0) ? 0.95 : 0.10
                lowPixels[y * 16 + x] = Float16(v).bitPattern
            }
        }
        lowRes.replace(
            region: MTLRegionMake2D(0, 0, 16, 16),
            mipmapLevel: 0,
            withBytes: lowPixels,
            bytesPerRow: 16 * MemoryLayout<UInt16>.stride
        )
        let smoothRGBA = harness.makeRGBATexture()
        let retroRGBA = harness.makeRGBATexture()
        let metallicPalette = harness.makePaletteBuffer(.metallic)
        var smoothPresent = harness.defaultUniforms(display: .upwards, palette: .metallic, retroGrid: false)
        var retroPresent = harness.defaultUniforms(display: .upwards, palette: .metallic, retroGrid: true)
        harness.dispatch(harness.presentPipeline, input: lowRes, output: smoothRGBA, uniforms: &smoothPresent, buffer1: metallicPalette)
        harness.dispatch(harness.presentPipeline, input: lowRes, output: retroRGBA, uniforms: &retroPresent, buffer1: metallicPalette)
        XCTAssertGreaterThan(
            meanAbsDiffRGBA(harness.readRGBA(smoothRGBA), harness.readRGBA(retroRGBA)),
            0.01,
            "Retro grid nearest upscaling should preserve crisp pixel blocks rather than bilinearly blending"
        )

        // 3. Sub-texel retro-grid advection (quiet Oil Shimmer at slow speed) must not stall at zero motion.
        var bandSeed = [Float](repeating: 0, count: 64 * 64)
        for y in 52..<60 {
            for x in 0..<64 {
                bandSeed[y * 64 + x] = 0.9
            }
        }
        let ping = harness.makeScalarTexture(fill: bandSeed)
        let pong = harness.makeScalarTexture(fill: [Float](repeating: 0, count: 64 * 64))
        let pair = [ping, pong]
        for frame in 0..<16 {
            var quietSlow = harness.defaultUniforms(
                frame: UInt64(frame + 1),
                feedback: .oilShimmer,
                retroGrid: true,
                audioInfluence: 0.0,
                speed: 0.42
            )
            harness.dispatch(harness.feedbackPipeline, input: pair[frame & 1], output: pair[(frame & 1) ^ 1], uniforms: &quietSlow)
        }
        let risen = harness.readScalar(pair[0])
        var upperEnergy: Float = 0
        for y in 40..<52 {
            for x in 0..<64 {
                upperEnergy += risen[y * 64 + x]
            }
        }
        XCTAssertGreaterThan(upperEnergy, 1.0, "Temporal dithering must allow retro-grid sub-texel flames to rise instead of stalling")

        // 4. MetalRenderer simulationDimensions maps 16:10 displays to 400x250 in retro mode.
        let retroDims = MetalRenderer.simulationDimensions(for: CGSize(width: 2560, height: 1600), retroGrid: true)
        XCTAssertEqual(retroDims.width, 400)
        XCTAssertEqual(retroDims.height, 250)
        let nativeDims = MetalRenderer.simulationDimensions(for: CGSize(width: 2560, height: 1600), retroGrid: false)
        XCTAssertEqual(nativeDims.width, 2560)
        XCTAssertEqual(nativeDims.height, 1600)
    }
}
