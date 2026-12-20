//
//  OutputTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import Testing
import TingraEventBus
import TingraPlugInKit

/// The NDI output: the name in its URL, what NDI is handed, and its life.
@Suite("Output")
struct OutputTests {
    /// A service over scripted senders.
    ///
    /// - Parameters:
    ///   - log: Where the senders record their calls.
    ///   - receivers: The receivers each sender reports.
    ///   - clock: The clock.
    ///   - eventBus: The bus.
    ///   - ownSources: Where the names sent under are recorded.
    /// - Returns: The service.
    private func makeService(
        log: SenderLog, receivers: Int = 0, clock: TestClock = TestClock(), eventBus: EventBus = EventBus(),
        ownSources: OwnSources = OwnSources()
    ) -> any StreamingService {
        NetworkOutputProvider(
            ownSources: ownSources, clock: clock, eventBus: eventBus,
            makeSender: { ScriptedSender(name: $0, frameRate: $1, receivers: receivers, log: log) }
        ).makeStreamingService(configuration: StreamConfiguration(frameRate: 30))
    }

    /// A destination for a URL.
    ///
    /// - Parameter url: The URL's text.
    /// - Returns: The destination.
    private func destination(_ url: String = "ndi:Tingra%20Program") throws -> Destination {
        Destination(url: try #require(URL(string: url)))
    }

    /// A program frame.
    ///
    /// - Parameters:
    ///   - width: The width in pixels.
    ///   - height: The height in pixels.
    ///   - format: The pixel format.
    /// - Returns: The frame.
    private func frame(
        width: Int = 16, height: Int = 8, format: OSType = kCVPixelFormatType_32BGRA
    ) throws -> CapturedFrame {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, width, height, format, attributes, &buffer)
        return CapturedFrame(pixelBuffer: try #require(buffer), presentationTime: .zero)
    }

    /// Program audio in a format, from samples already in that format's layout.
    ///
    /// - Parameters:
    ///   - format: The format.
    ///   - frameCount: The samples per channel.
    ///   - fill: Writes the samples.
    /// - Returns: The audio.
    private func audio(
        _ format: AVAudioFormat, frameCount: Int, fill: (AVAudioPCMBuffer) -> Void
    ) throws -> CapturedAudio {
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)))
        buffer.frameLength = AVAudioFrameCount(frameCount)
        fill(buffer)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)), presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: frameCount, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer)
        let created = try #require(sampleBuffer)
        #expect(
            CMSampleBufferSetDataBufferFromAudioBufferList(
                created, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                bufferList: buffer.audioBufferList) == noErr)
        return CapturedAudio(sampleBuffer: created)
    }

    /// Silent mono sound of a length.
    ///
    /// - Parameter milliseconds: The length.
    /// - Returns: The audio.
    private func silence(milliseconds: Int) throws -> CapturedAudio {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        return try audio(format, frameCount: 48 * milliseconds) { _ in }
    }

    // MARK: - The provider

    @Test("The provider serves ndi, with one NDI template, no stream key page, and no parameters")
    func provider() throws {
        let provider = NetworkOutputProvider(
            ownSources: OwnSources(), clock: TestClock(), eventBus: EventBus(), makeSender: { _, _ in nil })
        #expect(provider.schemes == ["ndi"])
        #expect(provider.parameters.isEmpty)
        let template = try #require(provider.destinationTemplates.first)
        #expect(provider.destinationTemplates.count == 1)
        #expect(template.name == "NDI" && template.id == "ndi")
        #expect(template.url.absoluteString == "ndi:Tingra%20Program")
        #expect(template.streamKeyPageURL == nil)
        #expect(try NetworkOutputProvider.sourceName(from: template.url) == "Tingra Program")
    }

    @Test("Activation registers the output, and not without NDI's runtime")
    func registration() async throws {
        let outputs = RecordingOutputRegistry()
        let plugIn = NetworkVideoPlugIn(loadRuntime: { emptyRuntime }, makeDiscovery: { _ in SourceDiscovery { nil } })
        try await plugIn.activate(
            in: makeContext(inputs: RecordingInputRegistry(), eventBus: EventBus(), outputs: outputs))
        #expect(outputs.providers.map(\.schemes) == [["ndi"]])

        let without = RecordingOutputRegistry()
        let missing = NetworkVideoPlugIn(
            loadRuntime: { throw NDIRuntimeError.notInstalled(searched: []) },
            makeDiscovery: { _ in SourceDiscovery { nil } })
        try await missing.activate(
            in: makeContext(inputs: RecordingInputRegistry(), eventBus: EventBus(), outputs: without))
        #expect(without.providers.isEmpty)
    }

    @Test("An output Tingra refuses is reported, and the inputs still register")
    func refusedRegistration() async throws {
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let inputs = RecordingInputRegistry()
        let discovery = SourceDiscovery(firstRoundTimeout: 1, waitTimeout: 1) {
            ScriptedFinder(script: [(true, [source("A (1)")])])
        }
        let plugIn = NetworkVideoPlugIn(loadRuntime: { emptyRuntime }, makeDiscovery: { _ in discovery })
        try await plugIn.activate(
            in: makeContext(inputs: inputs, eventBus: bus, outputs: RecordingOutputRegistry(refuses: true)))
        discovery.stop()
        let events = await recorder.finish()
        #expect(events.contains { $0.name == "output.unavailable" && $0.group == .error })
        #expect(inputs.inputs.count == 1)
    }

    // MARK: - The name in the URL

    @Test(
        "Everything after the scheme, percent-decoded, is the source name",
        arguments: [
            ("ndi:Tingra%20Program", "Tingra Program"),
            ("NDI:Studio", "Studio"),
            ("ndi:Caf%C3%A9%20%F0%9F%8E%AC", "Café 🎬"),
            ("ndi:Stage%20(Wide)", "Stage (Wide)"),
            ("ndi:50%25", "50%"),
            ("ndi:A:B", "A:B"),
            ("ndi:One?Two#Three", "One?Two#Three"),
        ])
    func sourceName(url: String, name: String) throws {
        #expect(try NetworkOutputProvider.sourceName(from: try #require(URL(string: url))) == name)
    }

    @Test(
        "A URL with no name receivers could read is refused, naming the fix",
        arguments: ["ndi:", "ndi:%20%20", "ndi://", "ndi:%00", "ndi:%3F*"])
    func blankName(url: String) async throws {
        let log = SenderLog()
        let service = makeService(log: log)
        let blank = try destination(url)
        let error = await #expect(throws: StreamingServiceError.self) { try await service.start(to: blank) }
        #expect(error?.identifier == .invalidArgument)
        #expect(error?.description.contains("ndi:Tingra%20Program") == true)
        #expect(log.calls.isEmpty)
    }

    // MARK: - Starting and stopping

    @Test("Starting makes a sender with the URL's name and the program's frame rate")
    func start() async throws {
        let log = SenderLog()
        let service = makeService(log: log)
        try await service.start(to: try destination())
        #expect(log.calls == [.made(name: "Tingra Program", frameRate: 30)])
        await service.stop()
        #expect(log.calls.last == .freed)
    }

    @Test("When NDI cannot send under the name, starting throws and names the name and the fix")
    func refusedName() async throws {
        let service = NetworkOutputProvider(
            ownSources: OwnSources(), clock: TestClock(), eventBus: EventBus(), makeSender: { _, _ in nil }
        ).makeStreamingService(configuration: StreamConfiguration())
        let target = try destination()
        let error = await #expect(throws: StreamingServiceError.self) { try await service.start(to: target) }
        #expect(error?.identifier == .connectionFailed)
        #expect(error?.description.contains("Tingra Program") == true)
        #expect(error?.description.contains("destination's URL") == true)
        await service.send(video: try frame())
        #expect(await service.statistics().framesPerSecond == 0)
        await service.stop()
    }

    @Test("Stopping twice frees the sender once and finishes the events, which report nothing")
    func stopTwice() async throws {
        let log = SenderLog()
        let service = makeService(log: log)
        try await service.start(to: try destination())
        await service.stop()
        await service.stop()
        #expect(log.calls.count { $0 == .freed } == 1)
        var count = 0
        for await _ in service.events { count += 1 }
        #expect(count == 0)
    }

    @Test("Stopping an output that never started is safe, and so is sending to it")
    func stopWithoutStart() async throws {
        let log = SenderLog()
        let service = makeService(log: log)
        await service.send(video: try frame())
        await service.send(audio: try silence(milliseconds: 10))
        await service.stop()
        #expect(log.calls.isEmpty)
    }

    @Test("Starting again frees the first sender before making the next, so the name is free")
    func startAgain() async throws {
        let log = SenderLog()
        let service = makeService(log: log)
        try await service.start(to: try destination())
        try await service.start(to: try destination())
        await service.stop()
        let made = SenderLog.Call.made(name: "Tingra Program", frameRate: 30)
        #expect(
            log.calls == [
                made, .finishedVideo(lastIsReadable: nil), .freed, made, .finishedVideo(lastIsReadable: nil), .freed,
            ])
    }

    /// A service whose senders end only once a gate opens, and which, like
    /// NDI, allows one sender at a time under the name.
    ///
    /// - Parameters:
    ///   - log: Where the senders record their calls.
    ///   - ending: Holds each sender's end.
    /// - Returns: The service.
    private func makeSlowToEndService(log: SenderLog, ending: Gate) -> any StreamingService {
        NetworkOutputProvider(
            ownSources: OwnSources(), clock: TestClock(), eventBus: EventBus(),
            makeSender: { name, frameRate in
                guard isFree(log) else { return nil }
                return ScriptedSender(name: name, frameRate: frameRate, ending: ending, log: log)
            }
        ).makeStreamingService(configuration: StreamConfiguration(frameRate: 30))
    }

    /// Lets other tasks run as far as they can.
    private func letOthersRun() async {
        for _ in 0..<200 { await Task.yield() }
    }

    @Test("A start that overlaps a restart waits for the name to be free, and the last one sends")
    func overlappingRestarts() async throws {
        let log = SenderLog()
        let ending = Gate()
        let service = makeSlowToEndService(log: log, ending: ending)
        let target = try destination()
        try await service.start(to: target)
        let first = Task { try await service.start(to: target) }
        await log.wait { $0.contains(.finishedVideo(lastIsReadable: nil)) }
        let second = Task { try await service.start(to: target) }
        await letOthersRun()
        ending.open()
        await #expect(throws: StreamingServiceError.self) { try await first.value }
        await #expect(throws: Never.self) { try await second.value }
        #expect(!isFree(log))
        await service.stop()
        #expect(isFree(log))
    }

    @Test("A stop that overlaps another returns only once the sender is freed")
    func overlappingStops() async throws {
        let log = SenderLog()
        let ending = Gate()
        let service = makeSlowToEndService(log: log, ending: ending)
        try await service.start(to: try destination())
        let first = Task { await service.stop() }
        await log.wait { $0.contains(.finishedVideo(lastIsReadable: nil)) }
        let second = Task {
            await service.stop()
            return isFree(log)
        }
        await letOthersRun()
        ending.open()
        #expect(await second.value)
        await first.value
    }

    @Test("A stop during a restart leaves nothing sending, and the restart throws")
    func stopDuringRestart() async throws {
        let log = SenderLog()
        let ending = Gate()
        let service = makeSlowToEndService(log: log, ending: ending)
        let target = try destination()
        try await service.start(to: target)
        let restart = Task { try await service.start(to: target) }
        await log.wait { $0.contains(.finishedVideo(lastIsReadable: nil)) }
        let stop = Task { await service.stop() }
        await letOthersRun()
        ending.open()
        await stop.value
        #expect(isFree(log))
        await #expect(throws: StreamingServiceError.self) { try await restart.value }
        #expect(isFree(log))
    }

    // MARK: - Picture

    @Test("A frame stays readable until NDI has the next one, and the last until NDI is done")
    func frameLifetime() async throws {
        let log = SenderLog()
        let service = makeService(log: log)
        try await service.start(to: try destination())
        for count in 1...3 {
            await service.send(video: try frame())
            await log.wait { calls in calls.count { if case .video = $0 { true } else { false } } == count }
        }
        await service.stop()
        #expect(
            Array(log.calls.dropFirst()) == [
                .video(width: 16, height: 8, previousIsReadable: nil),
                .video(width: 16, height: 8, previousIsReadable: true),
                .video(width: 16, height: 8, previousIsReadable: true),
                .finishedVideo(lastIsReadable: true),
                .freed,
            ])
    }

    @Test("A frame in another pixel format is reported once, dropped, and not counted")
    func unsupportedFrame() async throws {
        let log = SenderLog()
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let service = makeService(log: log, eventBus: bus)
        try await service.start(to: try destination())
        for count in 1...2 {
            await service.send(video: try frame(format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
            // Sound queued after the frame shows the thread has taken the frame.
            await service.send(audio: try silence(milliseconds: 10))
            await log.wait { calls in calls.count { if case .audio = $0 { true } else { false } } == count }
        }
        await service.stop()
        #expect(await service.statistics().framesPerSecond == 0)
        let events = await recorder.finish()
        #expect(events.count { $0.name == "output.video.unsupportedFormat" && $0.group == .error } == 1)
    }

    @Test("A picture's rows are read at the buffer's own stride")
    func pictureLayout() throws {
        let frame = try frame(width: 17, height: 3)
        let picture = try #require(ProgramPicture(frame.pixelBuffer))
        #expect(picture.width == 17 && picture.height == 3)
        #expect(picture.bytesPerRow == CVPixelBufferGetBytesPerRow(frame.pixelBuffer))
    }

    @Test("The color tag sent with every frame reads as BT.709")
    func colorTag() {
        #expect(VideoColorInfo.parse(metadata: VideoColorInfo.bt709Metadata) == .bt709)
        for attribute in ["transfer", "matrix", "primaries"] {
            #expect(VideoColorInfo.bt709Metadata.contains(#"\#(attribute)="bt_709""#))
        }
    }

    // MARK: - Sound

    @Test("Program sound goes out channel after channel, with full scale at 20 dB over NDI's reference")
    func audioLevel() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let captured = try audio(format, frameCount: 3) { buffer in
            for (index, value) in [Float(1), -0.5, 0.1].enumerated() {
                buffer.floatChannelData?[0][index] = value
                buffer.floatChannelData?[1][index] = -value
            }
        }
        let sent = try #require(SentAudio(captured))
        #expect(sent == SentAudio(sampleRate: 48000, channelCount: 2, samples: [10, -5, 1, -10, 5, -1]))
        #expect(sent.sampleCount == 3 && sent.channelStride == 12)
        #expect(sent != SentAudio(sampleRate: 44100, channelCount: 2, samples: sent.samples))
    }

    @Test("Sound sent and received again comes back at the level it left")
    func levelRoundTrip() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let captured = try audio(format, frameCount: 2) { buffer in
            buffer.floatChannelData?[0][0] = 1
            buffer.floatChannelData?[1][1] = 0.25
        }
        let sent = try #require(SentAudio(captured))
        let received = sent.samples.withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap {
                ReceivedAudio.copy(
                    from: $0, channelCount: sent.channelCount, sampleCount: sent.sampleCount,
                    channelStride: sent.channelStride, sampleRate: sent.sampleRate, takesFullScale: false)
            }
        }
        #expect(received?.channels == [[1, 0], [0, 0.25]])
    }

    @Test("Interleaved 16-bit sound at another rate is laid out by channel and keeps its rate")
    func interleavedAudio() throws {
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44100, channels: 2, interleaved: true))
        let captured = try audio(format, frameCount: 2) { buffer in
            for (index, value) in [Int16(16384), -16384, 8192, 0].enumerated() {
                buffer.int16ChannelData?[0][index] = value
            }
        }
        let sent = try #require(SentAudio(captured))
        #expect(sent == SentAudio(sampleRate: 44100, channelCount: 2, samples: [5, 2.5, -5, 0]))
    }

    @Test("Sound reaches the sender in the order it was sent")
    func audioOrder() async throws {
        let log = SenderLog()
        let service = makeService(log: log)
        try await service.start(to: try destination())
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        for value in 1...5 {
            await service.send(
                audio: try audio(format, frameCount: 1) { $0.floatChannelData?[0][0] = Float(value) })
        }
        await log.wait { $0.count == 6 }
        await service.stop()
        let values = log.calls.compactMap { call -> Float? in
            if case .audio(let audio) = call { audio.samples.first } else { nil }
        }
        #expect(values == [10, 20, 30, 40, 50])
    }

    // MARK: - The queue

    @Test("The queue keeps the newest frame and about a second of the newest sound")
    func queueBounds() throws {
        var queue = SendQueue()
        let nothing = queue.take()
        #expect(nothing == nil)
        queue.add(try frame(width: 16))
        let newest = try frame(width: 32)
        queue.add(newest)
        for _ in 0..<15 { queue.add(try silence(milliseconds: 100)) }
        let last = try silence(milliseconds: 100)
        queue.add(last)
        let taken = queue.take()
        let batch = try #require(taken)
        #expect(batch.frame?.pixelBuffer === newest.pixelBuffer)
        #expect((9...10).contains(batch.audio.count))
        #expect(batch.audio.last?.sampleBuffer === last.sampleBuffer)
        let afterwards = queue.take()
        #expect(afterwards == nil)
    }

    @Test("Sound moved onto the stream's timeline still counts at the length it plays")
    func queueBoundsRebasedSound() throws {
        var queue = SendQueue()
        for _ in 0..<50 {
            queue.add(try #require(try silence(milliseconds: 10).rebased(by: .zero)))
        }
        let half = queue.take()
        #expect(half?.audio.count == 50)
        for _ in 0..<150 {
            queue.add(try #require(try silence(milliseconds: 10).rebased(by: .zero)))
        }
        let full = queue.take()
        #expect((99...100).contains(full?.audio.count ?? 0))
    }

    @Test("One buffer longer than the bound is still sent")
    func longBuffer() throws {
        var queue = SendQueue()
        queue.add(try silence(milliseconds: 1500))
        let batch = queue.take()
        #expect(batch?.audio.count == 1)
    }

    // MARK: - Statistics

    @Test("The frame rate counts the last second only")
    func frameRate() {
        var counter = FrameRateCounter()
        #expect(counter.framesPerSecond(at: 0) == 0)
        for index in 0..<90 { counter.record(at: Double(index) / 30) }
        #expect(counter.framesPerSecond(at: 89.0 / 30) == 30)
        #expect(counter.framesPerSecond(at: 89.0 / 30 + 0.5) == 15)
        #expect(counter.framesPerSecond(at: 10) == 0)
        #expect(counter != FrameRateCounter())
    }

    @Test("Statistics report frames and receivers, and say no bytes are counted")
    func statistics() async throws {
        let log = SenderLog()
        let clock = TestClock()
        clock.set(5)
        let service = makeService(log: log, receivers: 2, clock: clock)
        #expect(
            await service.statistics()
                == StreamingStatistics(
                    bytesSent: 0, bytesPerSecond: 0, framesPerSecond: 0, connectedReceivers: 0, countsBytes: false))
        try await service.start(to: try destination())
        await service.send(video: try frame())
        // The second send starts once the first has been counted.
        await log.wait { $0.count == 2 }
        await service.send(audio: try silence(milliseconds: 10))
        await log.wait { $0.count == 3 }
        #expect(
            await service.statistics()
                == StreamingStatistics(
                    bytesSent: 0, bytesPerSecond: 0, framesPerSecond: 1, connectedReceivers: 2, countsBytes: false))
        clock.set(7)
        #expect(await service.statistics().framesPerSecond == 0)
        await service.stop()
        #expect(await service.statistics().connectedReceivers == 0)
    }

    @Test("A receiver that connects before anything is sent is counted")
    func receiversWithoutMedia() async throws {
        let service = makeService(log: SenderLog(), receivers: 2)
        try await service.start(to: try destination())
        let statistics = await service.statistics()
        #expect(statistics.connectedReceivers == 2)
        #expect(statistics.framesPerSecond == 0)
        await service.stop()
    }

    @Test("Asking for statistics while the output stops always gets an answer")
    func statisticsWhileStopping() async throws {
        for _ in 0..<50 {
            let service = makeService(log: SenderLog(), receivers: 1)
            try await service.start(to: try destination())
            async let asked = service.statistics()
            async let stopped: Void = service.stop()
            #expect((0...1).contains(await asked.connectedReceivers ?? -1))
            await stopped
        }
    }

    // MARK: - This Tingra's own sources

    @Test("A source this process sends is left out until NDI's list drops it, and others are not")
    func ownSourcesHidden() {
        let own = OwnSources()
        let list = [source("STUDIO (Tingra Program)"), source("STUDIO (Camera)")]
        #expect(own.visible(in: list) == list)
        let sender = own.recording { ScriptedSender(name: "Tingra Program", frameRate: 30, log: SenderLog()) }
        #expect(sender != nil)
        #expect(own.visible(in: list).map(\.name) == ["STUDIO (Camera)"])
        own.ended("STUDIO (Tingra Program)")
        #expect(own.visible(in: list).map(\.name) == ["STUDIO (Camera)"])
        #expect(own.visible(in: [source("STUDIO (Camera)")]).map(\.name) == ["STUDIO (Camera)"])
        #expect(own.visible(in: list) == list)
    }

    @Test("A source sent again before NDI's list dropped it stays hidden")
    func ownSourceRestarted() {
        let own = OwnSources()
        let list = [source("STUDIO (Show)")]
        _ = own.recording { ScriptedSender(name: "Show", frameRate: 30, log: SenderLog()) }
        own.ended("STUDIO (Show)")
        _ = own.recording { ScriptedSender(name: "Show", frameRate: 30, log: SenderLog()) }
        #expect(own.visible(in: []).isEmpty)
        #expect(own.visible(in: list).isEmpty)
    }

    @Test("A sender NDI could not make hides nothing")
    func ownSourceNotMade() {
        let own = OwnSources()
        #expect(own.recording { nil } == nil)
        #expect(own.visible(in: [source("STUDIO (Show)")]).count == 1)
    }

    @Test("Discovery reports no arrival or departure for this process's own source")
    func discoveryHidesOwn() async throws {
        let own = OwnSources()
        let service = makeService(log: SenderLog(), ownSources: own)
        try await service.start(to: try destination())
        let discovery = SourceDiscovery(ownSources: own, firstRoundTimeout: 1, waitTimeout: 1) {
            ScriptedFinder(script: [
                (true, [source("STUDIO (Tingra Program)"), source("A (1)")]),
                (true, [source("A (1)")]),
                (true, [source("A (1)"), source("STUDIO (Tingra Program)")]),
                (true, [source("A (1)"), source("STUDIO (Tingra Program)"), source("B (1)")]),
            ])
        }
        let started = try #require(await discovery.start())
        #expect(started.initial.map(\.name) == ["A (1)"])
        var changes = started.changes.makeAsyncIterator()
        #expect(await changes.next() == SourceListChange(arrived: [source("B (1)")], departed: []))
        discovery.stop()
        await service.stop()
    }
}

/// Whether every sender made has been freed, so NDI would allow the name.
///
/// - Parameter log: Where the senders record their calls.
/// - Returns: Whether the name is free.
private func isFree(_ log: SenderLog) -> Bool {
    let calls = log.calls
    return calls.count { if case .made = $0 { true } else { false } } == calls.count { $0 == .freed }
}
