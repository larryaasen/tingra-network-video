//
//  NetworkOutputService.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Synchronization
import TingraPlugInKit

/// One NDI destination of one stream: the program as an NDI source while
/// started (PLUGINS.md, Decision 62).
///
/// The session hands frames to its destinations one after another, so nothing
/// in a send waits for NDI: each only queues for the ``SenderSession``'s
/// thread. NDI has no server to lose, so ``events`` never reports a loss.
///
/// Starts and stops run one at a time, in the order asked for, because NDI
/// allows a name once on a computer: a start must find the sender before it
/// freed, and a stop must not return while one is still being freed.
final class NetworkOutputService: StreamingService {
    /// The service's connection events: none, ever. Finishes at ``stop()``.
    let events: AsyncStream<StreamingServiceEvent>

    /// Finishes ``events``.
    private let eventContinuation: AsyncStream<StreamingServiceEvent>.Continuation

    /// What each session needs besides the name.
    private let configuration: SenderSession.Configuration

    /// The running session, and how many times starting or stopping was asked.
    private let state = Mutex<State>(State())

    /// What ``state`` holds.
    private struct State {
        /// The running session, while started.
        var session: SenderSession?
        /// Counts every start and stop, so a start overtaken by a later call
        /// makes no sender, or frees the one it made.
        var generation = 0
        /// The start or stop asked for last. The next one waits for it.
        var last: Task<Void, any Error>?
    }

    /// Creates a service that has not started.
    ///
    /// - Parameter configuration: What each session needs besides the name.
    init(configuration: SenderSession.Configuration) {
        self.configuration = configuration
        (events, eventContinuation) = AsyncStream.makeStream(of: StreamingServiceEvent.self)
    }

    /// Makes NDI's sender under the name in the destination's URL. Starting
    /// again frees the sender before it first, so a restart keeps its name.
    ///
    /// - Parameter destination: The destination.
    /// - Throws: A `StreamingServiceError` when the URL has no name or NDI
    ///   cannot send under it.
    func start(to destination: Destination) async throws {
        let name = try NetworkOutputProvider.sourceName(from: destination.url)
        try await replaceSession { generation in
            let overtaken = StreamingServiceError.connectionRejected(
                "The NDI® output “\(name)” was stopped before it finished starting. Start it again.")
            guard self.state.withLock({ $0.generation == generation }) else { throw overtaken }
            let session = try await SenderSession.start(name: name, configuration: self.configuration)
            let isCurrent = self.state.withLock { state in
                guard state.generation == generation else { return false }
                state.session = session
                return true
            }
            guard isCurrent else {
                await session.stop()
                throw overtaken
            }
        }
    }

    /// Stops the running session, then starts what replaces it, once every
    /// start and stop asked for earlier has finished.
    ///
    /// The work has a task of its own, so a canceled caller cannot leave the
    /// name taken. Sends stop reaching the running session at once.
    ///
    /// - Parameter start: Starts the replacement; handed the generation it
    ///   belongs to.
    /// - Throws: What `start` throws.
    private func replaceSession(with start: @escaping @Sendable (_ generation: Int) async throws -> Void) async throws {
        let work = state.withLock { state in
            let previous = state.last
            let session = state.session
            state.session = nil
            state.generation += 1
            let generation = state.generation
            let work = Task {
                _ = await previous?.result
                await session?.stop()
                try await start(generation)
            }
            state.last = work
            return work
        }
        try await work.value
    }

    /// Queues a program frame. Dropped while not started.
    ///
    /// - Parameter frame: The frame, immutable from here on.
    func send(video frame: CapturedFrame) async {
        state.withLock { $0.session }?.enqueue(frame)
    }

    /// Queues program audio. Dropped while not started.
    ///
    /// - Parameter buffer: The buffer, immutable from here on.
    func send(audio buffer: CapturedAudio) async {
        state.withLock { $0.session }?.enqueue(buffer)
    }

    /// The frames NDI took in the last second and the receivers connected. NDI
    /// reports no bytes, so none are counted.
    ///
    /// - Returns: The statistics.
    func statistics() async -> StreamingStatistics {
        let delivery = await state.withLock { $0.session }?.delivery()
        return StreamingStatistics(
            bytesSent: 0, bytesPerSecond: 0, framesPerSecond: delivery?.framesPerSecond ?? 0,
            connectedReceivers: delivery?.receivers ?? 0, countsBytes: false)
    }

    /// Frees NDI's sender and finishes ``events``. Safe to call more than once.
    func stop() async {
        // Starting nothing in its place, it has nothing to throw.
        try? await replaceSession { _ in }
        eventContinuation.finish()
    }
}
