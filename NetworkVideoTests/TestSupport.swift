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

    /// No ticks: nothing under test paces itself.
    func tick(every duration: CMTime) -> AsyncStream<CMTime> {
        AsyncStream { $0.finish() }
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
/// - Returns: The context.
func makeContext(inputs: RecordingInputRegistry, eventBus: EventBus, clock: TestClock = TestClock()) -> PlugInContext {
    PlugInContext(
        eventBus: eventBus, clock: clock, inputs: inputs, outputs: DiscardingOutputRegistry(),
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

/// A source with no address.
///
/// - Parameter name: The full NDI name.
/// - Returns: The source.
func source(_ name: String) -> NetworkSource {
    NetworkSource(name: name, urlAddress: nil)
}
