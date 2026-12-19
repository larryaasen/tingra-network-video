//
//  SendQueue.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CoreMedia
import TingraPlugInKit

/// What waits for an NDI output's thread: the newest frame only, and about a
/// second of sound, so a stalled output holds a bounded amount of memory and
/// never falls further behind.
struct SendQueue: Sendable {
    /// The most sound held, in seconds.
    static let audioSeconds = 1.0

    /// What the thread takes at once.
    struct Batch: Sendable {
        /// The waiting sound, oldest first.
        let audio: [CapturedAudio]
        /// The newest frame, if one waits.
        let frame: CapturedFrame?
    }

    /// Whether the session is asked to end.
    var isStopping = false

    /// The newest frame not taken yet.
    private var frame: CapturedFrame?

    /// The sound not taken yet, oldest first.
    private var audio: [CapturedAudio] = []

    /// Adds a frame, replacing one that waits.
    ///
    /// - Parameter frame: The frame.
    mutating func add(_ frame: CapturedFrame) {
        self.frame = frame
    }

    /// Adds sound, dropping the oldest while more than ``audioSeconds`` waits.
    ///
    /// - Parameter buffer: The sound.
    mutating func add(_ buffer: CapturedAudio) {
        audio.append(buffer)
        var seconds = audio.reduce(0) { $0 + Self.seconds(of: $1) }
        while seconds > Self.audioSeconds, audio.count > 1 {
            seconds -= Self.seconds(of: audio.removeFirst())
        }
    }

    /// Takes everything that waits.
    ///
    /// - Returns: What waited, or nil when nothing did.
    mutating func take() -> Batch? {
        guard frame != nil || !audio.isEmpty else { return nil }
        let batch = Batch(audio: audio, frame: frame)
        audio = []
        frame = nil
        return batch
    }

    /// How long a buffer plays, or zero when it does not say.
    ///
    /// - Parameter buffer: The sound.
    /// - Returns: The seconds.
    private static func seconds(of buffer: CapturedAudio) -> Double {
        let duration = CMSampleBufferGetDuration(buffer.sampleBuffer)
        return duration.isNumeric ? duration.seconds : 0
    }
}

/// Counts the frames handed over in the last second.
struct FrameRateCounter: Equatable, Sendable {
    /// When each frame of the last second was handed over, oldest first.
    private var times: [Double] = []

    /// Counts a frame.
    ///
    /// - Parameter time: When it was handed over, in seconds.
    mutating func record(at time: Double) {
        times.removeAll { $0 <= time - 1 }
        times.append(time)
    }

    /// The frames handed over in the second before a time.
    ///
    /// - Parameter time: The time, in seconds.
    /// - Returns: The number of frames.
    func framesPerSecond(at time: Double) -> Int {
        times.count { $0 > time - 1 }
    }
}
