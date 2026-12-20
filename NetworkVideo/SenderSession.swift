//
//  SenderSession.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CoreMedia
import Foundation
import Synchronization
import TingraEventBus
import TingraPlugInKit

/// One running NDI output: NDI's sender on a thread of its own (PLUGINS.md,
/// Decision 62).
///
/// The stream's frames and sound are queued without waiting, so NDI can never
/// hold up the stream's other destinations or its recording. The thread sleeps
/// until something is queued, a count is asked for, or a stop is, then hands NDI
/// the waiting sound and the newest frame. The sender and the frame NDI is reading stay on
/// the thread.
final class SenderSession: Sendable {
    /// Makes NDI's sender for a source name and a frame rate.
    typealias MakeSender = @Sendable (_ name: String, _ frameRate: Int) -> (any ProgramSender)?

    /// What a session needs besides the source name, all `Sendable`.
    struct Configuration: Sendable {
        /// The program's frames per second.
        let frameRate: Int
        /// Where the source's full name is recorded, so discovery hides it.
        let ownSources: OwnSources
        /// The clock the delivered frame rate is measured on.
        let clock: any EngineClock
        /// The host's event bus.
        let eventBus: EventBus
        /// Makes NDI's sender; called once, on the session's thread.
        let makeSender: MakeSender
    }

    /// What the operator sees of the delivery.
    struct Delivery: Equatable, Sendable {
        /// The frames handed to NDI in the last second.
        let framesPerSecond: Int
        /// The receivers connected.
        let receivers: Int
    }

    /// The source name receivers see after the computer's.
    private let name: String

    /// What the session needs.
    private let configuration: Configuration

    /// What waits for the thread, and whether it is asked to end.
    private let queue = Mutex<SendQueue>(SendQueue())

    /// Wakes the thread. Signaled with its lock held, after ``queue`` changes,
    /// so the thread cannot miss a change between its look and its wait.
    private let wake = NSCondition()

    /// The frames handed over lately, and the receivers last counted.
    private let delivered = Mutex<(rate: FrameRateCounter, receivers: Int)>((FrameRateCounter(), 0))

    /// Finishes when the thread has freed NDI's sender.
    private let finished: AsyncStream<Never>

    /// The thread's side of ``finished``.
    private let finishedContinuation: AsyncStream<Never>.Continuation

    /// Creates a session whose thread has not started.
    ///
    /// - Parameters:
    ///   - name: The source name.
    ///   - configuration: What the session needs.
    private init(name: String, configuration: Configuration) {
        self.name = name
        self.configuration = configuration
        (finished, finishedContinuation) = AsyncStream.makeStream(of: Never.self)
    }

    /// Makes NDI's sender on a new thread and starts sending what is queued.
    ///
    /// - Parameters:
    ///   - name: The source name receivers see after the computer's.
    ///   - configuration: What the session needs.
    /// - Returns: The running session.
    /// - Throws: `StreamingServiceError.connectionRejected` when NDI cannot send
    ///   under the name.
    static func start(name: String, configuration: Configuration) async throws -> SenderSession {
        let session = SenderSession(name: name, configuration: configuration)
        try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, any Error>) in
            let thread = Thread {
                session.run(started: started)
            }
            thread.name = "com.moonwink.tingra.networkvideo.send"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
        return session
    }

    /// Queues a frame, replacing one the thread has not taken yet.
    ///
    /// - Parameter frame: The program frame.
    func enqueue(_ frame: CapturedFrame) {
        change { $0.add(frame) }
    }

    /// Queues sound, dropping the oldest beyond what ``SendQueue`` holds.
    ///
    /// - Parameter audio: The program audio.
    func enqueue(_ audio: CapturedAudio) {
        change { $0.add(audio) }
    }

    /// What has been delivered as of now. The thread counts the receivers
    /// afresh, since one may come or go while nothing is being sent.
    ///
    /// - Returns: The frame rate and the receivers; those last counted once the
    ///   session is stopping.
    func delivery() async -> Delivery {
        await withCheckedContinuation { (counted: CheckedContinuation<Void, Never>) in
            let isWaiting = change { queue in
                guard !queue.isStopping else { return false }
                queue.add(counted)
                return true
            }
            if !isWaiting { counted.resume() }
        }
        let now = configuration.clock.now.seconds
        return delivered.withLock {
            Delivery(framesPerSecond: $0.rate.framesPerSecond(at: now), receivers: $0.receivers)
        }
    }

    /// Stops sending, dropping what is queued, and waits until NDI's sender is
    /// freed. Safe to call more than once.
    ///
    /// The wait has a task of its own, because a canceled caller's would end at
    /// once, with the source's name still taken.
    func stop() async {
        change { $0.isStopping = true }
        let finished = finished
        await Task { for await _ in finished {} }.value
    }

    /// Changes the queue, then wakes the thread.
    ///
    /// - Parameter body: The change.
    /// - Returns: What the change returns.
    private func change<Result: Sendable>(_ body: (inout SendQueue) -> Result) -> Result {
        let result = queue.withLock { body(&$0) }
        wake.lock()
        wake.signal()
        wake.unlock()
        return result
    }

    /// Sleeps until something is queued or the session is stopping. Once it is
    /// stopping, the callers still waiting for a count are answered.
    ///
    /// - Returns: What was queued, or nil when the session is stopping.
    private func nextBatch() -> SendQueue.Batch? {
        wake.lock()
        defer { wake.unlock() }
        while true {
            let (isStopping, batch) = queue.withLock { ($0.isStopping, $0.take()) }
            if isStopping {
                batch?.counts.forEach { $0.resume() }
                return nil
            }
            if let batch { return batch }
            wake.wait()
        }
    }

    /// The thread's body.
    ///
    /// - Parameter started: Resumed once the sender exists, or with the reason
    ///   it does not.
    private func run(started: CheckedContinuation<Void, any Error>) {
        defer { finishedContinuation.finish() }
        guard let fullName = send(started: started) else { return }
        configuration.ownSources.ended(fullName)
        configuration.eventBus.trace(
            "output.stopped", domain: NetworkVideoPlugIn.eventDomain, params: ["name": .string(fullName)])
    }

    /// Makes the sender, sends until the session stops, and frees the sender by
    /// returning.
    ///
    /// - Parameter started: Resumed once the sender exists, or with the reason
    ///   it does not.
    /// - Returns: The source's full name, or nil when nothing was sent.
    private func send(started: CheckedContinuation<Void, any Error>) -> String? {
        let sender = configuration.ownSources.recording {
            configuration.makeSender(name, configuration.frameRate)
        }
        guard let sender else {
            started.resume(
                throwing: StreamingServiceError.connectionRejected(
                    "NDI® could not send as “\(name)”. Another destination or app on this Mac may already be sending "
                        + "under that name, or the name may be too long. Change the name after ndi: in the "
                        + "destination's URL, then start again."))
            return nil
        }
        let fullName = sender.sourceName ?? name
        configuration.eventBus.trace(
            "output.started", domain: NetworkVideoPlugIn.eventDomain, params: ["name": .string(fullName)])
        started.resume()
        var loop = SendLoop(sender: sender, name: fullName, configuration: configuration)
        while let batch = nextBatch() {
            for audio in batch.audio {
                loop.send(audio)
            }
            let sentFrame = batch.frame.map { loop.send($0) } ?? false
            loop.reportTally()
            let receivers = sender.connectionCount
            let now = configuration.clock.now.seconds
            delivered.withLock { delivered in
                if sentFrame { delivered.rate.record(at: now) }
                delivered.receivers = receivers
            }
            batch.counts.forEach { $0.resume() }
        }
        loop.finish()
        return fullName
    }
}

/// The sending thread's state between sends: the sender, the frame NDI may
/// still be reading, and which problems have already been reported. Lives on
/// the thread.
private struct SendLoop {
    /// NDI's sender.
    let sender: any ProgramSender

    /// The source's full name, for event params.
    let name: String

    /// The session's configuration.
    let configuration: SenderSession.Configuration

    /// The frame last handed to NDI, kept readable until NDI is done with it.
    private var reading: ProgramPicture?

    /// Whether an unreadable frame has been reported.
    private var reportedVideo = false

    /// Whether unreadable sound has been reported.
    private var reportedAudio = false

    /// The tally last reported.
    private var reportedTally = SentTally()

    /// Creates the state for a sender that has sent nothing.
    ///
    /// - Parameters:
    ///   - sender: NDI's sender.
    ///   - name: The source's full name.
    ///   - configuration: The session's configuration.
    init(sender: any ProgramSender, name: String, configuration: SenderSession.Configuration) {
        self.sender = sender
        self.name = name
        self.configuration = configuration
    }

    /// Hands a frame to NDI and lets go of the one before it, which NDI is done
    /// with once the call returns.
    ///
    /// - Parameter frame: The program frame.
    /// - Returns: Whether NDI took it.
    mutating func send(_ frame: CapturedFrame) -> Bool {
        guard let picture = ProgramPicture(frame.pixelBuffer) else {
            report(&reportedVideo, event: "output.video.unsupportedFormat", what: "picture")
            return false
        }
        sender.sendVideo(picture)
        reading = picture
        return true
    }

    /// Hands sound to NDI at NDI's level.
    ///
    /// - Parameter audio: The program audio.
    mutating func send(_ audio: CapturedAudio) {
        guard let samples = SentAudio(audio) else {
            report(&reportedAudio, event: "output.audio.unsupportedFormat", what: "sound")
            return
        }
        sender.sendAudio(samples)
    }

    /// Reports the source's tally when receivers changed it.
    mutating func reportTally() {
        let tally = sender.tally
        guard tally != reportedTally else { return }
        reportedTally = tally
        configuration.eventBus.trace(
            "output.tally", domain: NetworkVideoPlugIn.eventDomain,
            params: [
                "name": .string(name), "program": .bool(tally.isOnProgram), "preview": .bool(tally.isOnPreview),
            ])
    }

    /// Waits until NDI is done with the last frame, then lets go of it.
    mutating func finish() {
        sender.finishVideo()
        reading = nil
    }

    /// Reports program media this output cannot read, once per session.
    ///
    /// - Parameters:
    ///   - reported: Whether it was already reported; set here.
    ///   - event: The event's name.
    ///   - what: What receivers go without, for the message.
    private func report(_ reported: inout Bool, event: String, what: String) {
        guard !reported else { return }
        reported = true
        configuration.eventBus.error(
            event, domain: NetworkVideoPlugIn.eventDomain,
            params: [
                "name": .string(name),
                "message": .string(
                    "The NDI® output \(name) cannot send \(what) in the format Tingra gave it, so receivers get no "
                        + "\(what). Update Tingra and Tingra Network Video to their latest versions."),
            ])
    }
}
