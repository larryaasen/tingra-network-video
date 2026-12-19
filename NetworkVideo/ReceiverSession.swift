//
//  ReceiverSession.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import TingraEventBus
import TingraPlugInKit

/// Why a network input could not start, each with the fix.
enum ReceiveError: Error, Equatable, CustomStringConvertible {
    /// NDI could not make a receiver for the source.
    case receiverUnavailable(source: String)
    /// The GPU conversion could not be set up.
    case converterUnavailable(FrameConversionError)

    /// The operator-facing message: the cause, then the fix.
    var description: String {
        switch self {
        case .receiverUnavailable(let source):
            "NDI® could not connect to \(source). Check that the source is still on the network, then start "
                + "the input again."
        case .converterUnavailable(let error):
            "Received video cannot be converted on this Mac: \(error)"
        }
    }
}

/// One running connection to an NDI source: NDI's receiver on a thread of its
/// own, blocked in `NDIlib_recv_capture_v3` for the next frame (PLUGINS.md,
/// Decision 61).
///
/// Each video frame is copied into staging buffers and NDI's frame is freed at
/// once, then converted on the GPU. Each audio frame is copied, brought to
/// Tingra's level, and freed. Both wait in a ``ReceiveBuffer`` that keeps
/// picture with sound, and are stamped with the master clock as they leave it.
/// The receiver and everything NDI hands over stay on the thread.
final class ReceiverSession: Sendable {
    /// The longest one capture call waits, in milliseconds. A return at the
    /// timeout does nothing but let the thread see a stop request, a new tally,
    /// or a held item come due sooner.
    static let captureTimeoutMilliseconds: UInt32 = 100

    /// The name receivers show the sender, so its operator sees who is watching.
    static let receiverName = "Tingra"

    /// Set by ``stop()``; the thread ends after its current wait.
    private let stopRequested = Atomic<Bool>(false)

    /// Finishes when the thread has freed NDI's receiver.
    private let finished: AsyncStream<Never>

    /// The thread's side of ``finished``.
    private let finishedContinuation: AsyncStream<Never>.Continuation

    /// What the thread needs, all `Sendable`.
    struct Configuration: Sendable {
        /// The source to connect to.
        let source: NetworkSource
        /// The input's id, for event params.
        let inputID: InputID
        /// NDI's runtime.
        let runtime: NDIRuntime
        /// The master clock.
        let clock: any EngineClock
        /// The host's event bus.
        let eventBus: EventBus
        /// Whether received samples are full scale (Decision 68), read per frame.
        let takesFullScale: @Sendable () -> Bool
        /// The input's latest tally, read between captures (Decision 63).
        let tally: @Sendable () -> InputTally
        /// Hands a stamped frame to the input's stream.
        let deliverVideo: @Sendable (CapturedFrame) -> Void
        /// Hands a stamped audio buffer to the input's stream.
        let deliverAudio: @Sendable (CapturedAudio) -> Void
    }

    /// Creates a session whose thread has not started.
    private init() {
        (finished, finishedContinuation) = AsyncStream.makeStream(of: Never.self)
    }

    /// Connects to a source and starts receiving.
    ///
    /// - Parameter configuration: The source, runtime, clock, and where frames go.
    /// - Returns: The running session.
    /// - Throws: A ``ReceiveError`` when NDI or the GPU cannot start.
    static func start(_ configuration: Configuration) async throws -> ReceiverSession {
        let session = ReceiverSession()
        try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, any Error>) in
            let thread = Thread {
                session.run(configuration, started: started)
            }
            thread.name = "com.moonwink.tingra.networkvideo.receive"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
        return session
    }

    /// Stops receiving and waits until NDI's receiver is freed. Safe to call
    /// more than once.
    func stop() async {
        stopRequested.store(true, ordering: .relaxed)
        for await _ in finished {}
    }

    /// The thread's body.
    ///
    /// - Parameters:
    ///   - configuration: The session's configuration.
    ///   - started: Resumed once the receiver exists, or with the reason it does not.
    private func run(_ configuration: Configuration, started: CheckedContinuation<Void, any Error>) {
        defer { finishedContinuation.finish() }
        let converter: FrameConverter
        do {
            converter = try FrameConverter()
        } catch {
            started.resume(throwing: ReceiveError.converterUnavailable(error))
            return
        }
        let api = configuration.runtime.api
        guard let receiver = Self.makeReceiver(api: api, source: configuration.source) else {
            started.resume(throwing: ReceiveError.receiverUnavailable(source: configuration.source.displayName))
            return
        }
        defer { api.recv_destroy?(receiver) }
        var tally = TallyReporter()
        started.resume()
        var loop = ReceiveLoop(configuration: configuration, converter: converter)
        while !stopRequested.load(ordering: .relaxed) {
            tally.report(configuration.tally(), to: receiver, api: api)
            loop.receiveNext(from: receiver)
        }
    }

    /// Makes NDI's receiver, asking for NDI's best native format at full
    /// bandwidth (Decision 67), progressive frames, and no fields.
    ///
    /// - Parameters:
    ///   - api: NDI's function table.
    ///   - source: The source to connect to.
    /// - Returns: The receiver, or nil when NDI cannot make one.
    private static func makeReceiver(api: NDIlib_v6, source: NetworkSource) -> NDIlib_recv_instance_t? {
        guard let create = api.recv_create_v3 else { return nil }
        return source.name.withCString { name in
            receiverName.withCString { receiverName in
                withOptionalCString(source.urlAddress) { url in
                    var settings = NDIlib_recv_create_v3_t()
                    settings.source_to_connect_to.p_ndi_name = name
                    settings.source_to_connect_to.p_url_address = url
                    settings.color_format = NDIlib_recv_color_format_best
                    settings.bandwidth = NDIlib_recv_bandwidth_highest
                    settings.allow_video_fields = false
                    settings.p_ndi_recv_name = receiverName
                    return create(&settings)
                }
            }
        }
    }

    /// Calls a closure with a C string for an optional Swift string.
    ///
    /// - Parameters:
    ///   - string: The string, or nil.
    ///   - body: Called with the C string, or nil.
    /// - Returns: The closure's result.
    private static func withOptionalCString<Result>(
        _ string: String?, _ body: (UnsafePointer<CChar>?) -> Result
    ) -> Result {
        guard let string else { return body(nil) }
        return string.withCString { body($0) }
    }
}

/// The receive thread's state between captures: the receive buffer, the
/// converter, and which problems have already been reported. Lives on the
/// thread.
private struct ReceiveLoop {
    /// The session's configuration.
    let configuration: ReceiverSession.Configuration

    /// The GPU conversion.
    let converter: FrameConverter

    /// Picture and sound waiting to leave together.
    var buffer = ReceiveBuffer<CVPixelBuffer, ReceivedAudio>()

    /// FourCCs already reported as unsupported, so each is reported once.
    var reportedFormats: Set<UInt32> = []

    /// Whether video conversion is in a reported stall.
    var videoStalled = false

    /// The last frame metadata read, and what it said, so a source's
    /// unchanging metadata is parsed once.
    var lastColor: (metadata: String?, info: VideoColorInfo) = (nil, .bt709)

    /// Hands on what is due, waits for the next frame or the next due item,
    /// and takes what arrives.
    ///
    /// - Parameter receiver: NDI's receiver.
    mutating func receiveNext(from receiver: NDIlib_recv_instance_t) {
        let api = configuration.runtime.api
        let now = configuration.clock.now.seconds
        releaseDue(at: now)
        let timeout = buffer.nextRelease.map { due in
            UInt32(min(max((due - now) * 1000, 0).rounded(.up), Double(ReceiverSession.captureTimeoutMilliseconds)))
        }
        var video = NDIlib_video_frame_v2_t()
        var audio = NDIlib_audio_frame_v3_t()
        guard let capture = api.recv_capture_v3 else { return }
        let type = capture(receiver, &video, &audio, nil, timeout ?? ReceiverSession.captureTimeoutMilliseconds)
        switch type {
        case NDIlib_frame_type_video:
            takeVideo(&video, from: receiver)
        case NDIlib_frame_type_audio:
            takeAudio(&audio, from: receiver)
        default:
            break
        }
    }

    /// Stamps every due item with the master clock and hands it on.
    ///
    /// - Parameter now: The master clock time in seconds.
    private mutating func releaseDue(at now: Double) {
        for item in buffer.release(upTo: now) {
            let time = configuration.clock.now
            switch item {
            case .video(let pixelBuffer):
                configuration.deliverVideo(CapturedFrame(pixelBuffer: pixelBuffer, presentationTime: time))
            case .audio(let samples):
                guard let captured = samples.capturedAudio(at: time) else { continue }
                configuration.deliverAudio(captured)
            }
        }
    }

    /// Stages a video frame, frees NDI's copy, converts it, and buffers it.
    ///
    /// - Parameters:
    ///   - video: NDI's frame.
    ///   - receiver: The receiver that owns it.
    private mutating func takeVideo(_ video: inout NDIlib_video_frame_v2_t, from receiver: NDIlib_recv_instance_t) {
        let api = configuration.runtime.api
        let arrival = configuration.clock.now.seconds
        let senderTime = Self.seconds(fromNDITimestamp: video.timestamp)
        let staged: StagedFrame?
        if let layout = VideoLayout(fourCC: video.FourCC), let data = video.p_data, video.xres > 0, video.yres > 0 {
            let metadata = video.p_metadata.map { String(cString: $0) }
            if metadata != lastColor.metadata {
                lastColor = (metadata, VideoColorInfo.parse(metadata: metadata))
            }
            do {
                staged = try converter.stage(
                    layout: layout, width: Int(video.xres), height: Int(video.yres),
                    stride: Int(video.line_stride_in_bytes), data: UnsafeRawPointer(data), color: lastColor.info)
            } catch {
                staged = nil
                reportVideoStall(error)
            }
        } else {
            staged = nil
            reportUnsupported(fourCC: UInt32(truncatingIfNeeded: video.FourCC.rawValue))
        }
        api.recv_free_video_v2?(receiver, &video)
        guard let staged else { return }
        do {
            let converted = try converter.convert(staged)
            reportVideoResumed()
            if let crossing = buffer.receiveVideo(converted, arrival: arrival, senderTime: senderTime) {
                report(crossing)
            }
        } catch {
            reportVideoStall(error)
        }
    }

    /// Copies an audio frame at Tingra's level, frees NDI's copy, and buffers it.
    ///
    /// - Parameters:
    ///   - audio: NDI's frame.
    ///   - receiver: The receiver that owns it.
    private mutating func takeAudio(_ audio: inout NDIlib_audio_frame_v3_t, from receiver: NDIlib_recv_instance_t) {
        let arrival = configuration.clock.now.seconds
        let senderTime = Self.seconds(fromNDITimestamp: audio.timestamp)
        var samples: ReceivedAudio?
        if audio.FourCC == NDIlib_FourCC_audio_type_FLTP, let data = audio.p_data {
            samples = ReceivedAudio.copy(
                from: UnsafeRawPointer(data), channelCount: Int(audio.no_channels),
                sampleCount: Int(audio.no_samples), channelStride: Int(audio.channel_stride_in_bytes),
                sampleRate: Int(audio.sample_rate), takesFullScale: configuration.takesFullScale())
        }
        configuration.runtime.api.recv_free_audio_v3?(receiver, &audio)
        guard let samples else { return }
        if let crossing = buffer.receiveAudio(samples, arrival: arrival, senderTime: senderTime) {
            report(crossing)
        }
    }

    /// NDI's 100-nanosecond sender timestamp in seconds, or nil when NDI has none.
    ///
    /// - Parameter timestamp: The frame's `timestamp`.
    /// - Returns: Seconds, or nil for NDI's undefined value or zero.
    static func seconds(fromNDITimestamp timestamp: Int64) -> Double? {
        guard timestamp != Int64.max, timestamp != 0 else { return nil }
        return Double(timestamp) / 10_000_000
    }

    /// Reports a frame layout this plug-in does not take, once per layout.
    ///
    /// - Parameter fourCC: The frame's FourCC.
    private mutating func reportUnsupported(fourCC: UInt32) {
        guard reportedFormats.insert(fourCC).inserted else { return }
        configuration.eventBus.error(
            "video.unsupportedFormat", domain: NetworkVideoPlugIn.eventDomain,
            params: [
                "id": .string(configuration.inputID.rawValue),
                "fourCC": .string(VideoLayout.name(of: fourCC)),
                "message": .string(
                    "\(configuration.source.displayName) sent video in a format Tingra Network Video does not take "
                        + "(\(VideoLayout.name(of: fourCC))). Its frames are dropped."),
            ])
    }

    /// Reports the start of a run of frames that could not be converted.
    ///
    /// - Parameter error: Why the frame could not be converted.
    private mutating func reportVideoStall(_ error: FrameConversionError) {
        guard !videoStalled else { return }
        videoStalled = true
        configuration.eventBus.error(
            "video.stalled", domain: NetworkVideoPlugIn.eventDomain,
            params: [
                "id": .string(configuration.inputID.rawValue),
                "reason": .string(error.reason),
                "message": .string(error.description),
            ])
    }

    /// Reports the end of a run of frames that could not be converted.
    private mutating func reportVideoResumed() {
        guard videoStalled else { return }
        videoStalled = false
        configuration.eventBus.event(
            "video.resumed", domain: NetworkVideoPlugIn.eventDomain,
            params: ["id": .string(configuration.inputID.rawValue)])
    }

    /// Reports picture and sound arriving further apart than the receive
    /// buffer holds, and their coming back within it.
    ///
    /// - Parameter crossing: The crossing.
    private func report(_ crossing: ReceiveBuffer<CVPixelBuffer, ReceivedAudio>.BoundCrossing) {
        let (name, gap) =
            switch crossing {
            case .exceeded(let gap): ("sync.beyondBound", gap)
            case .withinBound(let gap): ("sync.withinBound", gap)
            }
        configuration.eventBus.event(
            name, domain: NetworkVideoPlugIn.eventDomain,
            params: [
                "id": .string(configuration.inputID.rawValue),
                "gapMilliseconds": .double((gap * 1000).rounded()),
                "boundMilliseconds": .double((buffer.bound * 1000).rounded()),
            ])
    }
}
