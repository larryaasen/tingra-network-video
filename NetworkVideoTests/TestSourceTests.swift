//
//  TestSourceTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CoreVideo
import Foundation
import Testing
import TingraEventBus
import TingraPlugInKit

/// The test source: what it shows and plays, and its switch.
@Suite("Test source")
struct TestSourceTests {
    /// Three ticks of the pattern's frame rate.
    private static let ticks = [0, 1.0 / 30, 2.0 / 30]

    /// A test source over scripted senders.
    ///
    /// - Parameters:
    ///   - log: Where the senders record their calls.
    ///   - tally: The tally each sender reports.
    ///   - eventBus: The bus.
    /// - Returns: The source, switched off.
    private func makeSource(
        log: SenderLog, tally: SentTally = SentTally(), eventBus: EventBus = EventBus()
    ) -> TestSource {
        TestSource(
            clock: TestClock(ticks: Self.ticks), eventBus: eventBus,
            makeSender: { ScriptedSender(name: $0, frameRate: $1, tally: tally, log: log) })
    }

    /// The pixels of one row.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - buffer: The picture.
    /// - Returns: The pixels, as little-endian BGRA.
    private func pixels(ofRow row: Int, in buffer: CVPixelBuffer) throws -> [UInt32] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)) + row * CVPixelBufferGetBytesPerRow(buffer)
        return (0..<CVPixelBufferGetWidth(buffer)).map { base.load(fromByteOffset: $0 * 4, as: UInt32.self) }
    }

    // MARK: - The pattern

    @Test("The picture is seven bars in BT.709 with a white stripe over them, the same on every row")
    func picture() throws {
        let buffer = try TestPattern().picture(at: 0)
        let top = try pixels(ofRow: 0, in: buffer)
        #expect(top.count == 1280 && CVPixelBufferGetHeight(buffer) == 720)
        #expect(top[..<TestPattern.stripeWidth].allSatisfy { $0 == .max })
        let centers = (0..<7).map { top[$0 * 1280 / 7 + 91] }
        #expect(centers == TestPattern.bars)
        #expect(try pixels(ofRow: 719, in: buffer) == top)
        let primaries = CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil) as? String
        #expect(primaries == kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
    }

    @Test("The stripe crosses the picture, stays inside it, and starts over")
    func stripe() {
        #expect(TestPattern.stripeColumn(at: 0) == 0)
        #expect(TestPattern.stripeColumn(at: 2) == 632)
        #expect(TestPattern.stripeColumn(at: 3.9999) <= 1280 - TestPattern.stripeWidth)
        #expect(TestPattern.stripeColumn(at: 4) == 0)
        #expect(TestPattern.stripeColumn(at: -1) == 0)
    }

    @Test("The tone is stereo, peaks 20 dB below full scale, and carries on without a break")
    func tone() throws {
        var pattern = try TestPattern()
        #expect(pattern.sound(through: 0).sampleCount == 0)
        let first = pattern.sound(through: 1.0 / 30)
        let second = pattern.sound(through: 2.0 / 30)
        #expect(first.sampleCount == 1600 && second.sampleCount == 1600)
        #expect(first.channels.count == 2 && first.channels[0] == first.channels[1])
        let samples = first.channels[0] + second.channels[0]
        #expect(abs((samples.max() ?? 0) - 0.1) < 0.0001)
        let steps = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        #expect((steps.max() ?? 1) < 0.0132)
    }

    @Test("After a long gap the tone is one second, and time going back adds none")
    func toneAfterGap() throws {
        var pattern = try TestPattern()
        #expect(pattern.sound(through: 3600).sampleCount == 48_000)
        #expect(pattern.sound(through: 1800).sampleCount == 0)
        #expect(pattern.sound(through: 3600.5).sampleCount == 24_000)
    }

    // MARK: - The switch

    @Test("Switched on, it sends bars and the tone at NDI's reference level; switched off, it frees the sender")
    func onAndOff() async {
        let log = SenderLog()
        let source = makeSource(log: log)
        await source.setOn(true)
        await log.wait { calls in
            let samples = calls.reduce(0) { if case .audio(let audio) = $1 { $0 + audio.sampleCount } else { $0 } }
            return samples == 3200 && calls.contains { if case .video = $0 { true } else { false } }
        }
        await source.setOn(false)
        let calls = log.calls
        #expect(calls.first == .made(name: "Tingra Test Bars", frameRate: 30))
        #expect(calls.contains(.video(width: 1280, height: 720, previousIsReadable: nil)))
        let peak = calls.compactMap { if case .audio(let audio) = $0 { audio.samples.max() } else { nil } }.max()
        #expect(abs((peak ?? 0) - 1) < 0.001)
        #expect(calls.last == .freed)
    }

    @Test("Repeating the switch changes nothing, and each switch on after off makes one new sender")
    func repeats() async {
        let log = SenderLog()
        let source = makeSource(log: log)
        await source.setOn(false)
        #expect(log.calls.isEmpty)
        for round in 1...2 {
            await source.setOn(true)
            await source.setOn(true)
            await log.wait { calls in
                calls.count { if case .made = $0 { true } else { false } } == round
            }
            await source.setOn(false)
            await source.setOn(false)
            #expect(log.calls.count { $0 == .freed } == round)
        }
        #expect(log.calls.count { if case .made = $0 { true } else { false } } == 2)
    }

    @Test("When NDI cannot send under the name, an error names it and the fix, and switching again retries")
    func nameTaken() async throws {
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let source = TestSource(clock: TestClock(ticks: Self.ticks), eventBus: bus, makeSender: { _, _ in nil })
        for _ in 1...2 {
            await source.setOn(true)
            await source.setOn(false)
        }
        let errors = await recorder.finish().filter { $0.name == "testSource.unavailable" }
        #expect(errors.count == 2)
        let error = try #require(errors.first)
        #expect(error.group == .error && error.domain == NetworkVideoPlugIn.eventDomain)
        guard case .string(let message) = error.params?["message"] else {
            Issue.record("The error carries no message.")
            return
        }
        #expect(message.contains("Tingra Test Bars") && message.contains("off and on again"))
    }

    @Test("A tally receivers set is reported once, not with every frame")
    func tally() async {
        let log = SenderLog()
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let source = makeSource(log: log, tally: SentTally(isOnProgram: true), eventBus: bus)
        await source.setOn(true)
        await log.wait { calls in
            let samples = calls.reduce(0) { if case .audio(let audio) = $1 { $0 + audio.sampleCount } else { $0 } }
            return samples == 3200
        }
        await source.setOn(false)
        let reports = await recorder.finish().filter { $0.name == "output.tally" }
        #expect(reports.count == 1)
        #expect(reports.first?.params?["program"] == .bool(true))
        #expect(reports.first?.params?["preview"] == .bool(false))
        #expect(SentTally() != SentTally(isOnProgram: true))
        #expect(SentTally(isOnPreview: true) == SentTally(isOnPreview: true))
    }

    // MARK: - The plug-in's setting

    @Test("The plug-in offers one switch, off by default, once NDI's runtime is loaded")
    func setting() async throws {
        let plugIn = NetworkVideoPlugIn(loadRuntime: { emptyRuntime }, makeDiscovery: { _ in SourceDiscovery { nil } })
        #expect(plugIn.parameters.isEmpty)
        try await plugIn.activate(in: makeContext(inputs: RecordingInputRegistry(), eventBus: EventBus()))
        #expect(plugIn.parameters == [NetworkVideoPlugIn.testSourceParameter])
        #expect(NetworkVideoPlugIn.testSourceParameter.isOn(in: [:]) == false)

        let missing = NetworkVideoPlugIn(
            loadRuntime: { throw NDIRuntimeError.notInstalled(searched: []) },
            makeDiscovery: { _ in SourceDiscovery { nil } })
        try await missing.activate(in: makeContext(inputs: RecordingInputRegistry(), eventBus: EventBus()))
        #expect(missing.parameters.isEmpty)
        await missing.setParameters(["sendsTestSource": .bool(true)])
    }

    @Test("The setting starts and stops the source, which stays in Tingra's own list")
    func settingSwitches() async throws {
        let log = SenderLog()
        let ownSources = OwnSources()
        let plugIn = NetworkVideoPlugIn(
            loadRuntime: { emptyRuntime }, makeDiscovery: { _ in SourceDiscovery { nil } },
            makeSender: { ScriptedSender(name: $1, frameRate: $2, log: log) }, ownSources: ownSources)
        try await plugIn.activate(
            in: makeContext(
                inputs: RecordingInputRegistry(), eventBus: EventBus(), clock: TestClock(ticks: Self.ticks)))
        await plugIn.setParameters([:])
        #expect(log.calls.isEmpty)

        await plugIn.setParameters(["sendsTestSource": .bool(true)])
        await log.wait { !$0.isEmpty }
        let listed = [source("STUDIO (Tingra Test Bars)")]
        #expect(ownSources.visible(in: listed) == listed)

        await plugIn.setParameters(["sendsTestSource": .bool(false)])
        #expect(log.calls.last == .freed)
    }
}
