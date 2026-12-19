//
//  TestSource.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CoreMedia
import TingraEventBus
import TingraPlugInKit

/// The NDI source the operator switches on in the plug-in's settings, so there
/// is always something on the network to test with (PLUGINS.md, Decision 73).
///
/// It sends a ``TestPattern`` the way the NDI output sends the program, through
/// a ``SenderSession`` paced by the master clock. Unlike the program, it is not
/// hidden from Tingra's own source list: it cannot feed back, and being seen
/// there is the point.
actor TestSource {
    /// The source name receivers see after the computer's.
    static let name = "Tingra Test Bars"

    /// The source name this one sends under.
    private let name: String

    /// The master clock, which paces the pattern.
    private let clock: any EngineClock

    /// The host's event bus.
    private let eventBus: EventBus

    /// Makes NDI's sender.
    private let makeSender: SenderSession.MakeSender

    /// Whether the source is switched on, whether or not NDI could send it.
    private var isOn = false

    /// The run started last. The next one waits for it to end, which frees the
    /// name.
    private var run: Task<Void, Never>?

    /// Creates a source that is switched off.
    ///
    /// - Parameters:
    ///   - name: The source name receivers see after the computer's.
    ///   - clock: The master clock.
    ///   - eventBus: The host's event bus.
    ///   - makeSender: Makes NDI's sender for a source name and frame rate.
    init(
        name: String = TestSource.name, clock: any EngineClock, eventBus: EventBus,
        makeSender: @escaping SenderSession.MakeSender
    ) {
        self.name = name
        self.clock = clock
        self.eventBus = eventBus
        self.makeSender = makeSender
    }

    /// Switches the source on or off. Switching off returns once NDI's sender
    /// is freed. A repeat of the current state does nothing.
    ///
    /// - Parameter isOn: Whether to send.
    func setOn(_ isOn: Bool) async {
        guard isOn != self.isOn else { return }
        self.isOn = isOn
        guard isOn else {
            run?.cancel()
            await run?.value
            return
        }
        let previous = run
        run = Task {
            await previous?.value
            await send()
        }
    }

    /// Sends until the run is canceled, reporting what keeps it from sending.
    private func send() async {
        let session: SenderSession
        do {
            session = try await SenderSession.start(
                name: name,
                configuration: SenderSession.Configuration(
                    frameRate: TestPattern.frameRate,
                    // Its own record, which discovery never reads, so the
                    // source stays in Tingra's list.
                    ownSources: OwnSources(), clock: clock, eventBus: eventBus, makeSender: makeSender))
        } catch {
            report(
                "NDI® could not send the test source “\(name)”. Another app on this Mac may already be sending under "
                    + "that name. Quit it, then turn the test source off and on again in Tingra's settings.")
            return
        }
        do {
            try await play(into: session)
        } catch {
            report("The test source “\(name)” stopped because its picture could not be drawn: \(error)")
        }
        await session.stop()
    }

    /// Draws a picture and the sound since the last one on every tick.
    ///
    /// - Parameter session: Where they are sent.
    /// - Throws: A ``FrameConversionError`` when a picture cannot be drawn.
    private func play(into session: SenderSession) async throws {
        var pattern = try TestPattern()
        var started: CMTime?
        for await time in clock.tick(every: CMTime(value: 1, timescale: CMTimeScale(TestPattern.frameRate))) {
            let start = started ?? time
            started = start
            let elapsed = (time - start).seconds
            if let sound = pattern.sound(through: elapsed).capturedAudio(at: time) {
                session.enqueue(sound)
            }
            session.enqueue(CapturedFrame(pixelBuffer: try pattern.picture(at: elapsed), presentationTime: time))
        }
    }

    /// Reports why nothing is being sent.
    ///
    /// - Parameter message: The cause and the fix.
    private func report(_ message: String) {
        eventBus.error(
            "testSource.unavailable", domain: NetworkVideoPlugIn.eventDomain,
            params: ["name": .string(name), "message": .string(message)])
    }
}
