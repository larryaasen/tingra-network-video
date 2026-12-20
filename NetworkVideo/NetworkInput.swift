//
//  NetworkInput.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Synchronization
import TingraEventBus
import TingraPlugInKit

/// One NDI source as a Tingra input of kind `network` (PLUGINS.md, Decision 59).
///
/// Registering it connects to nothing: Tingra starts an input only while a shot
/// shows it or an unmuted strip hears it. ``start()`` connects through a
/// ``ReceiverSession`` and ``stop()`` frees it. A source that stops sending while
/// the input runs is not an error: the input keeps its claim, sends nothing,
/// and goes on when the source comes back.
final class NetworkInput: Input {
    /// The one setting a network input declares: whether the sender's samples
    /// are full scale. Off by default, which brings NDI's reference level to
    /// −20 dBFS; on for a sender that ignores NDI's level (Decision 68).
    static let fullScaleAudioParameter = Parameter(
        key: "fullScaleAudio", name: "Sender Uses Full-Scale Audio", defaultIsOn: false)

    /// `ndi:` and the source's full name.
    let id: InputID

    /// The source's own name, then its computer's (``NetworkSource/displayName``).
    let name: String

    /// A network feed.
    let kind = InputKind.network

    /// Picture and sound, since a source's tracks are known only once it is
    /// received; a source that sends no sound gives a silent strip.
    let media: InputMedia = [.video, .audio]

    /// The settings a host draws for the input.
    var parameters: [Parameter] {
        [Self.fullScaleAudioParameter]
    }

    /// The source this input receives.
    private let source: NetworkSource

    /// NDI's runtime.
    private let runtime: NDIRuntime

    /// The master clock frames are stamped with.
    private let clock: any EngineClock

    /// The host's event bus.
    private let eventBus: EventBus

    /// Whether received samples pass unchanged, read by the receive thread per frame.
    private let takesFullScale = Atomic<Bool>(false)

    /// The latest tally the host gave, kept while stopped so the next receiver
    /// starts with it, and read by the receive thread (PLUGINS.md, Decision 63).
    private let tally = Mutex<InputTally>(.unlit)

    /// The running session and the streams' consumers.
    private let state = Mutex<State>(State())

    /// What ``state`` holds.
    private struct State {
        /// The running connection, while started.
        var session: ReceiverSession?
        /// The single frame consumer, per the frame ownership rule.
        var frameContinuation: AsyncStream<CapturedFrame>.Continuation?
        /// The single audio consumer.
        var audioContinuation: AsyncStream<CapturedAudio>.Continuation?
    }

    /// The newest frame only: every frame consumer keeps the latest.
    static let frameBuffering: AsyncStream<CapturedFrame>.Continuation.BufferingPolicy = .bufferingNewest(1)

    /// About a second of audio: NDI senders commonly send a frame's worth of
    /// samples per audio frame, so 96 buffers covers a second at 60 frames a
    /// second and more at lower rates.
    static let audioBuffering: AsyncStream<CapturedAudio>.Continuation.BufferingPolicy = .bufferingNewest(96)

    /// Creates the input for a source.
    ///
    /// - Parameters:
    ///   - source: The NDI source.
    ///   - runtime: NDI's runtime.
    ///   - clock: The master clock.
    ///   - eventBus: The host's event bus.
    init(source: NetworkSource, runtime: NDIRuntime, clock: any EngineClock, eventBus: EventBus) {
        self.id = source.inputID
        self.name = source.displayName
        self.source = source
        self.runtime = runtime
        self.clock = clock
        self.eventBus = eventBus
    }

    /// Connects to the source. Starting a running input does nothing.
    ///
    /// - Throws: A ``ReceiveError`` when NDI or the GPU cannot start.
    func start() async throws {
        guard state.withLock({ $0.session == nil }) else { return }
        let configuration = ReceiverSession.Configuration(
            source: source,
            inputID: id,
            runtime: runtime,
            clock: clock,
            eventBus: eventBus,
            takesFullScale: { [weak self] in self?.takesFullScale.load(ordering: .relaxed) ?? false },
            tally: { [weak self] in self?.tally.withLock { $0 } ?? .unlit },
            deliverVideo: { [weak self] frame in self?.deliver(frame) },
            deliverAudio: { [weak self] audio in self?.deliver(audio) }
        )
        let session = try await ReceiverSession.start(configuration)
        let extra = state.withLock { state -> ReceiverSession? in
            guard state.session == nil else { return session }
            state.session = session
            return nil
        }
        if let extra {
            await extra.stop()
            return
        }
        eventBus.trace(
            "input.started", domain: NetworkVideoPlugIn.eventDomain,
            params: ["id": .string(id.rawValue), "name": .string(name)])
    }

    /// Hands a frame to the current frame consumer, if any.
    ///
    /// - Parameter frame: The stamped frame, transferred at yield.
    private func deliver(_ frame: CapturedFrame) {
        state.withLock { $0.frameContinuation }?.yield(frame)
    }

    /// Hands an audio buffer to the current audio consumer, if any.
    ///
    /// - Parameter audio: The stamped buffer, transferred at yield.
    private func deliver(_ audio: CapturedAudio) {
        state.withLock { $0.audioContinuation }?.yield(audio)
    }

    /// The stream of received frames. One consumer at a time: a new call
    /// finishes the previous stream and takes over.
    func frames() -> AsyncStream<CapturedFrame> {
        AsyncStream(bufferingPolicy: Self.frameBuffering) { continuation in
            let previous = state.withLock { state in
                let previous = state.frameContinuation
                state.frameContinuation = continuation
                return previous
            }
            previous?.finish()
        }
    }

    /// The stream of received audio. One consumer at a time: a new call
    /// finishes the previous stream and takes over.
    func audio() -> AsyncStream<CapturedAudio> {
        AsyncStream(bufferingPolicy: Self.audioBuffering) { continuation in
            let previous = state.withLock { state in
                let previous = state.audioContinuation
                state.audioContinuation = continuation
                return previous
            }
            previous?.finish()
        }
    }

    /// Disconnects, frees NDI's receiver, and finishes both streams. Safe to
    /// call more than once.
    func stop() async {
        let (session, frames, audio) = state.withLock { state in
            let taken = (state.session, state.frameContinuation, state.audioContinuation)
            state.session = nil
            state.frameContinuation = nil
            state.audioContinuation = nil
            return taken
        }
        frames?.finish()
        audio?.finish()
        guard let session else { return }
        await session.stop()
        eventBus.trace(
            "input.stopped", domain: NetworkVideoPlugIn.eventDomain,
            params: ["id": .string(id.rawValue), "name": .string(name)])
    }

    /// Applies the stored settings, live.
    ///
    /// - Parameter parameters: The host's stored payload.
    func setParameters(_ parameters: [String: JSONValue]) async {
        let isOn = Self.fullScaleAudioParameter.isOn(in: parameters) ?? false
        takesFullScale.store(isOn, ordering: .relaxed)
    }

    /// Keeps where the input's picture is now. The receive thread passes it to
    /// the source, so the source's own tally lamp lights; while the input is
    /// stopped it waits for the next receiver.
    ///
    /// - Parameter tally: The input's tally.
    func setTally(_ tally: InputTally) async {
        self.tally.withLock { $0 = tally }
    }
}
