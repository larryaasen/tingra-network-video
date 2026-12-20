//
//  TestSupport.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import CoreMedia
import Foundation
import Synchronization
import TingraEventBus
import TingraPlugInKit

/// A master clock whose time the test sets.
final class TestClock: EngineClock {
    /// The current time in seconds.
    private let seconds = Mutex<Double>(0)

    /// The current time.
    var now: CMTime {
        CMTime(seconds: seconds.withLock { $0 }, preferredTimescale: 1_000_000_000)
    }

    /// Sets the current time.
    ///
    /// - Parameter value: The time in seconds.
    func set(_ value: Double) {
        seconds.withLock { $0 = value }
    }

    /// The tick times every stream plays, in seconds.
    private let ticks: [Double]

    /// The streams handed out, kept open as a real clock's are.
    private let openTicks = Mutex<[AsyncStream<CMTime>.Continuation]>([])

    /// Creates a clock.
    ///
    /// - Parameter ticks: The tick times every stream plays at once and then
    ///   stays open, in seconds. With none, a stream ends at once.
    init(ticks: [Double] = []) {
        self.ticks = ticks
    }

    /// The scripted ticks.
    func tick(every duration: CMTime) -> AsyncStream<CMTime> {
        let (stream, continuation) = AsyncStream.makeStream(of: CMTime.self)
        guard !ticks.isEmpty else {
            continuation.finish()
            return stream
        }
        for tick in ticks {
            continuation.yield(CMTime(seconds: tick, preferredTimescale: 1_000_000_000))
        }
        openTicks.withLock { $0.append(continuation) }
        return stream
    }
}

/// An input registry that records what is registered.
final class RecordingInputRegistry: InputRegistering {
    /// The inputs registered and not unregistered, by id.
    private let registered = Mutex<[InputID: any Input]>([:])

    /// Every id unregistered, in order.
    private let unregisteredIDs = Mutex<[InputID]>([])

    /// Records an input; an id registered twice is refused, as the host's is.
    func register(_ input: any Input) async throws {
        try registered.withLock { inputs in
            guard inputs[input.id] == nil else { throw RegistryRefusal.duplicate(input.id) }
            inputs[input.id] = input
        }
    }

    /// Forgets an input.
    func unregister(_ id: InputID) async {
        registered.withLock { $0[id] = nil }
        unregisteredIDs.withLock { $0.append(id) }
    }

    /// The registered inputs, sorted by id.
    var inputs: [any Input] {
        registered.withLock { Array($0.values) }.sorted { $0.id.rawValue < $1.id.rawValue }
    }

    /// The ids unregistered, in order.
    var unregistered: [InputID] {
        unregisteredIDs.withLock { $0 }
    }

    /// Why a registration is refused.
    enum RegistryRefusal: Error {
        /// The id is already registered.
        case duplicate(InputID)
    }
}

/// An output registry that accepts and keeps nothing.
struct DiscardingOutputRegistry: OutputRegistering {
    /// Accepts a streaming provider.
    func register(_ provider: any StreamingServiceProvider) async throws {}
    /// Accepts a recording provider.
    func register(_ provider: any RecordingServiceProvider) async throws {}
}

/// An output registry that records the streaming providers registered, or
/// refuses every one.
final class RecordingOutputRegistry: OutputRegistering {
    /// Why a registration is refused.
    struct Refusal: Error {}

    /// Whether to refuse every provider.
    private let refuses: Bool

    /// The streaming providers registered, in order.
    private let registered = Mutex<[any StreamingServiceProvider]>([])

    /// Creates a registry.
    ///
    /// - Parameter refuses: Whether to refuse every provider.
    init(refuses: Bool = false) {
        self.refuses = refuses
    }

    /// Records or refuses a streaming provider.
    func register(_ provider: any StreamingServiceProvider) async throws {
        if refuses { throw Refusal() }
        registered.withLock { $0.append(provider) }
    }

    /// Accepts a recording provider.
    func register(_ provider: any RecordingServiceProvider) async throws {}

    /// The streaming providers registered, in order.
    var providers: [any StreamingServiceProvider] {
        registered.withLock { $0 }
    }
}

/// An effect registry that accepts and keeps nothing.
struct DiscardingEffectRegistry: EffectRegistering {
    /// Accepts an audio effect provider.
    func register(_ provider: any AudioEffectProvider) async throws {}
    /// Accepts a video effect provider.
    func register(_ provider: any VideoEffectProvider) async throws {}
}

/// A tool registry that accepts and keeps nothing.
struct DiscardingToolRegistry: ToolRegistering {
    /// Accepts a tool.
    func register(_ tool: any Tool) async throws {}
}

/// A context over a recording input registry, a test clock, and a bus.
///
/// - Parameters:
///   - inputs: The input registry.
///   - eventBus: The bus.
///   - clock: The clock.
///   - outputs: The output registry.
/// - Returns: The context.
func makeContext(
    inputs: RecordingInputRegistry, eventBus: EventBus, clock: TestClock = TestClock(),
    outputs: any OutputRegistering = DiscardingOutputRegistry()
) -> PlugInContext {
    PlugInContext(
        eventBus: eventBus, clock: clock, inputs: inputs, outputs: outputs,
        effects: DiscardingEffectRegistry(), tools: DiscardingToolRegistry())
}

/// Collects every event a bus sends until ``finish()``.
final class EventRecorder: Sendable {
    /// The bus.
    let bus: EventBus

    /// The task draining the bus's stream.
    private let collector: Task<[EventBusEvent], Never>

    /// Subscribes to a bus.
    ///
    /// - Parameter bus: The bus.
    init(bus: EventBus) {
        self.bus = bus
        let stream = bus.events()
        collector = Task {
            var events: [EventBusEvent] = []
            for await event in stream {
                events.append(event)
            }
            return events
        }
    }

    /// Ends the subscription and returns what was sent.
    ///
    /// - Returns: The events, in order.
    func finish() async -> [EventBusEvent] {
        bus.shutdown()
        return await collector.value
    }
}

/// A runtime whose function table is empty, for code that holds a runtime but
/// never calls NDI under test.
let emptyRuntime = NDIRuntime(api: NDIlib_v6(), path: "/test/libndi.dylib", version: "test")

/// A finder that plays back scripted lists: each wait takes the next list and
/// says the list changed; once the script runs out, waits briefly and says
/// nothing changed.
final class ScriptedFinder: SourceFinder {
    /// The lists still to play, each with whether NDI says it changed.
    private var script: [(changed: Bool, sources: [NetworkSource])]

    /// The list the finder holds now.
    private var current: [NetworkSource] = []

    /// Creates a finder over a script.
    ///
    /// - Parameter script: The lists, in order.
    init(script: [(changed: Bool, sources: [NetworkSource])]) {
        self.script = script
    }

    /// Takes the next scripted list.
    func waitForChange(timeoutMilliseconds: UInt32) -> Bool {
        guard !script.isEmpty else {
            Thread.sleep(forTimeInterval: 0.005)
            return false
        }
        let next = script.removeFirst()
        current = next.sources
        return next.changed
    }

    /// The list taken last.
    func currentSources() -> [NetworkSource] {
        current
    }
}

/// What a ``ScriptedSender`` was handed, shared with the test.
final class SenderLog: Sendable {
    /// One call on a sender.
    enum Call: Equatable, Sendable {
        /// The sender was made, with its name and frame rate.
        case made(name: String, frameRate: Int)
        /// A frame was sent: its size, and whether the frame before it could
        /// still be read during the call.
        case video(width: Int, height: Int, previousIsReadable: Bool?)
        /// Sound was sent.
        case audio(SentAudio)
        /// The last frame was waited for, and whether it could still be read.
        case finishedVideo(lastIsReadable: Bool?)
        /// The sender was freed.
        case freed
    }

    /// The calls so far.
    private let recorded = Mutex<[Call]>([])

    /// Yields a value per call, so a test waits for calls rather than time.
    private let arrivals: AsyncStream<Void>

    /// The sender's side of ``arrivals``.
    private let arrivalContinuation: AsyncStream<Void>.Continuation

    /// Creates an empty log.
    init() {
        (arrivals, arrivalContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Records a call.
    ///
    /// - Parameter call: The call.
    func record(_ call: Call) {
        recorded.withLock { $0.append(call) }
        arrivalContinuation.yield()
    }

    /// The calls so far, in order.
    var calls: [Call] {
        recorded.withLock { $0 }
    }

    /// Waits until the calls satisfy a condition.
    ///
    /// - Parameter condition: The condition.
    func wait(until condition: ([Call]) -> Bool) async {
        if condition(calls) { return }
        for await _ in arrivals where condition(calls) { return }
    }
}

/// Holds a sending thread where a test wants it until the test lets it go.
final class Gate: Sendable {
    /// Whether the gate is open.
    private let isOpen = Mutex(false)

    /// Wakes the threads held.
    private let condition = NSCondition()

    /// Blocks the calling thread until the gate is open.
    func pass() {
        condition.lock()
        defer { condition.unlock() }
        while !isOpen.withLock({ $0 }) { condition.wait() }
    }

    /// Opens the gate for good.
    func open() {
        isOpen.withLock { $0 = true }
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }
}

/// A sender that records what it is handed, named as NDI names one on a
/// computer called STUDIO.
final class ScriptedSender: ProgramSender {
    /// Where calls are recorded.
    private let log: SenderLog

    /// The frame last sent, watched but not kept alive.
    private weak var lastPicture: ProgramPicture?

    /// Whether any frame was sent.
    private var hasSentVideo = false

    /// The full name.
    let sourceName: String?

    /// The receivers connected.
    let connectionCount: Int

    /// The tally receivers report.
    let tally: SentTally

    /// Holds the sender's end, once the wait for the last frame is recorded.
    private let ending: Gate?

    /// Creates a sender.
    ///
    /// - Parameters:
    ///   - name: The source name.
    ///   - frameRate: The frame rate.
    ///   - receivers: The receivers connected.
    ///   - tally: The tally receivers report.
    ///   - ending: Holds the sender's end until opened, if given.
    ///   - log: Where calls are recorded.
    init(
        name: String, frameRate: Int, receivers: Int = 0, tally: SentTally = SentTally(), ending: Gate? = nil,
        log: SenderLog
    ) {
        self.log = log
        self.ending = ending
        self.tally = tally
        sourceName = "STUDIO (\(name))"
        connectionCount = receivers
        log.record(.made(name: name, frameRate: frameRate))
    }

    /// Records the sender's end.
    deinit {
        log.record(.freed)
    }

    /// Records a frame.
    func sendVideo(_ picture: ProgramPicture) {
        let previousIsReadable = hasSentVideo ? lastPicture != nil : nil
        hasSentVideo = true
        lastPicture = picture
        log.record(.video(width: picture.width, height: picture.height, previousIsReadable: previousIsReadable))
    }

    /// Records the wait for the last frame.
    func finishVideo() {
        log.record(.finishedVideo(lastIsReadable: hasSentVideo ? lastPicture != nil : nil))
        ending?.pass()
    }

    /// Records sound.
    func sendAudio(_ audio: SentAudio) {
        log.record(.audio(audio))
    }
}

/// A source with no address.
///
/// - Parameter name: The full NDI name.
/// - Returns: The source.
func source(_ name: String) -> NetworkSource {
    NetworkSource(name: name, urlAddress: nil)
}
