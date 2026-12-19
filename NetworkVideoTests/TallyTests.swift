//
//  TallyTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import Foundation
import Synchronization
import Testing
import TingraEventBus
import TingraPlugInKit

/// What a scripted receiver was asked to do, in order.
private enum ReceiverCall: Equatable, Sendable {
    /// NDI made a receiver.
    case made
    /// The receiver was told its tally.
    case tally(program: Bool, preview: Bool)
    /// The receiver was freed.
    case freed
}

/// Stands in for NDI's receiver functions, which are C functions and so can
/// hold no state of their own: the calls go to one stream the test reads.
/// The suite is serialized, so one test uses it at a time.
private enum ScriptedReceiver {
    /// Where calls go during a test.
    private static let calls = Mutex<AsyncStream<ReceiverCall>.Continuation?>(nil)

    /// Whether NDI says the receiver is connected when told a tally.
    private static let isConnected = Atomic<Bool>(true)

    /// Starts a fresh record of calls.
    ///
    /// - Parameter connected: What NDI answers when told a tally.
    /// - Returns: The calls, in order, as they happen.
    static func record(connected: Bool = true) -> AsyncStream<ReceiverCall> {
        let (stream, continuation) = AsyncStream.makeStream(of: ReceiverCall.self)
        isConnected.store(connected, ordering: .relaxed)
        calls.withLock { $0 = continuation }
        return stream
    }

    /// Adds a call to the record.
    ///
    /// - Parameter call: The call.
    private static func note(_ call: ReceiverCall) {
        _ = calls.withLock { $0?.yield(call) }
    }

    /// A runtime whose receiver connects to nothing and receives nothing.
    static var runtime: NDIRuntime {
        var api = NDIlib_v6()
        api.recv_create_v3 = { _ in
            ScriptedReceiver.note(.made)
            return OpaquePointer(bitPattern: 1)
        }
        api.recv_destroy = { _ in ScriptedReceiver.note(.freed) }
        api.recv_capture_v3 = { _, _, _, _, _ in
            usleep(1000)
            return NDIlib_frame_type_none
        }
        api.recv_set_tally = { _, tally in
            guard let tally = tally?.pointee else { return false }
            ScriptedReceiver.note(.tally(program: tally.on_program, preview: tally.on_preview))
            return ScriptedReceiver.isConnected.load(ordering: .relaxed)
        }
        return NDIRuntime(api: api, path: "/test/libndi.dylib", version: "test")
    }
}

/// Tally: what the source is told about where its picture is.
@Suite("Tally", .serialized)
struct TallyTests {
    /// The red lamp.
    private static let red = ReceiverCall.tally(program: true, preview: false)

    /// The green lamp.
    private static let green = ReceiverCall.tally(program: false, preview: true)

    /// Neither lamp.
    private static let dark = ReceiverCall.tally(program: false, preview: false)

    /// An input on a runtime.
    ///
    /// - Parameter runtime: The runtime it receives through.
    /// - Returns: The input, not started.
    private func makeInput(runtime: NDIRuntime = ScriptedReceiver.runtime) -> NetworkInput {
        NetworkInput(
            source: NetworkSource(name: "STUDIO (Camera 1)", urlAddress: nil), runtime: runtime, clock: TestClock(),
            eventBus: EventBus())
    }

    @Test("Program lights red alone, preview green alone, and unlit neither")
    func lamps() {
        #expect(TallyReporter.lamps(for: .program).on_program)
        #expect(!TallyReporter.lamps(for: .program).on_preview)
        #expect(!TallyReporter.lamps(for: .preview).on_program)
        #expect(TallyReporter.lamps(for: .preview).on_preview)
        #expect(!TallyReporter.lamps(for: .unlit).on_program)
        #expect(!TallyReporter.lamps(for: .unlit).on_preview)
    }

    @Test("While the input runs, each new tally reaches the source in turn")
    func running() async throws {
        var calls = ScriptedReceiver.record().makeAsyncIterator()
        let input = makeInput()
        try await input.start()
        #expect(await calls.next() == .made)
        await input.setTally(.preview)
        #expect(await calls.next() == Self.green)
        await input.setTally(.program)
        #expect(await calls.next() == Self.red)
        await input.setTally(.unlit)
        #expect(await calls.next() == Self.dark)
        await input.stop()
        #expect(await calls.next() == .freed)
    }

    @Test("A tally set while stopped waits for the receiver, and only the latest is sent")
    func stopped() async throws {
        var calls = ScriptedReceiver.record().makeAsyncIterator()
        let input = makeInput()
        await input.setTally(.preview)
        await input.setTally(.program)
        try await input.start()
        #expect(await calls.next() == .made)
        #expect(await calls.next() == Self.red)
        await input.stop()
        #expect(await calls.next() == .freed)
    }

    @Test("A repeated tally is no change, even when NDI says nothing is connected", arguments: [true, false])
    func repeated(connected: Bool) async throws {
        var calls = ScriptedReceiver.record(connected: connected).makeAsyncIterator()
        let input = makeInput()
        try await input.start()
        #expect(await calls.next() == .made)
        await input.setTally(.program)
        #expect(await calls.next() == Self.red)
        await input.setTally(.program)
        try await Task.sleep(for: .milliseconds(20))
        await input.setTally(.preview)
        #expect(await calls.next() == Self.green)
        await input.stop()
        #expect(await calls.next() == .freed)
    }

    @Test("A restarted input tells its new receiver the tally, changed or not while it was stopped")
    func restarted() async throws {
        var calls = ScriptedReceiver.record().makeAsyncIterator()
        let input = makeInput()
        await input.setTally(.program)
        try await input.start()
        #expect(await calls.next() == .made)
        #expect(await calls.next() == Self.red)
        await input.stop()
        #expect(await calls.next() == .freed)
        try await input.start()
        #expect(await calls.next() == .made)
        #expect(await calls.next() == Self.red)
        await input.stop()
        #expect(await calls.next() == .freed)
        await input.setTally(.preview)
        try await input.start()
        #expect(await calls.next() == .made)
        #expect(await calls.next() == Self.green)
        await input.stop()
        #expect(await calls.next() == .freed)
    }

    @Test("An unlit input tells its receiver nothing, since a new receiver is on neither bus")
    func unlit() async throws {
        var calls = ScriptedReceiver.record().makeAsyncIterator()
        let input = makeInput()
        await input.setTally(.program)
        await input.setTally(.unlit)
        try await input.start()
        await input.stop()
        #expect(await calls.next() == .made)
        #expect(await calls.next() == .freed)
    }

    @Test("A runtime with no tally function is survived")
    func missingFunction() async throws {
        var calls = ScriptedReceiver.record().makeAsyncIterator()
        var api = ScriptedReceiver.runtime.api
        api.recv_set_tally = nil
        let input = makeInput(runtime: NDIRuntime(api: api, path: "/test/libndi.dylib", version: "test"))
        await input.setTally(.program)
        try await input.start()
        await input.stop()
        #expect(await calls.next() == .made)
        #expect(await calls.next() == .freed)
    }
}
