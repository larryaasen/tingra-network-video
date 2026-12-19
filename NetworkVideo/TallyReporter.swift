//
//  TallyReporter.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import TingraPlugInKit

/// Passes an input's tally to the source one receiver is connected to, so the
/// source's own lamp lights (PLUGINS.md, Decision 63). Lives on the receive
/// thread, beside the receiver it speaks for.
struct TallyReporter {
    /// The tally NDI last had for this receiver. A new receiver is on neither
    /// bus, so an unlit input has nothing to say.
    private var reported = InputTally.unlit

    /// Creates a reporter for a receiver that has been told nothing yet.
    init() {}

    /// Tells NDI the tally when it differs from the last one told.
    ///
    /// NDI answers false while the receiver is not connected, which needs no
    /// retry: it keeps the tally and sends it when the source connects.
    ///
    /// - Parameters:
    ///   - tally: The input's latest tally.
    ///   - receiver: NDI's receiver.
    ///   - api: NDI's function table.
    mutating func report(_ tally: InputTally, to receiver: NDIlib_recv_instance_t, api: NDIlib_v6) {
        guard tally != reported else { return }
        reported = tally
        var lamps = Self.lamps(for: tally)
        _ = api.recv_set_tally?(receiver, &lamps)
    }

    /// NDI's two lamps for a tally: program alone is red, preview alone is
    /// green, and unlit clears both.
    ///
    /// - Parameter tally: The input's tally.
    /// - Returns: NDI's tally value.
    static func lamps(for tally: InputTally) -> NDIlib_tally_t {
        switch tally {
        case .program: NDIlib_tally_t(on_program: true, on_preview: false)
        case .preview: NDIlib_tally_t(on_program: false, on_preview: true)
        case .unlit: NDIlib_tally_t(on_program: false, on_preview: false)
        @unknown default: NDIlib_tally_t(on_program: false, on_preview: false)
        }
    }
}
