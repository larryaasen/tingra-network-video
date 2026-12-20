//
//  SendQueue.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import AudioToolbox
import CoreMedia
import TingraPlugInKit

/// What waits for an NDI output's thread: the newest frame only, and about a
/// second of sound, so a stalled output holds a bounded amount of memory and
/// never falls further behind. Callers waiting for the thread's latest count
/// wait here too.
struct SendQueue: Sendable {
    /// The most sound held, in seconds.
    static let audioSeconds = 1.0

    /// What the thread takes at once.
    struct Batch: Sendable {
        /// The waiting sound, oldest first.
        let audio: [CapturedAudio]
        /// The newest frame, if one waits.
        let frame: CapturedFrame?
        /// The callers to answer once the thread has counted.
        let counts: [CheckedContinuation<Void, Never>]
    }

    /// Whether the session is asked to end.
    var isStopping = false

    /// The newest frame not taken yet.
    private var frame: CapturedFrame?

    /// The sound not taken yet, oldest first.
    private var audio: [CapturedAudio] = []

    /// The callers waiting for the thread to count.
    private var counts: [CheckedContinuation<Void, Never>] = []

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

    /// Adds a caller to answer once the thread has counted.
    ///
    /// - Parameter count: Resumed by whoever takes it.
    mutating func add(_ count: CheckedContinuation<Void, Never>) {
        counts.append(count)
    }

    /// Takes everything that waits.
    ///
    /// - Returns: What waited, or nil when nothing did.
    mutating func take() -> Batch? {
        guard frame != nil || !audio.isEmpty || !counts.isEmpty else { return nil }
        let batch = Batch(audio: audio, frame: frame, counts: counts)
        audio = []
        frame = nil
        counts = []
        return batch
    }

    /// How long a buffer plays, or zero when it does not say. Counted from its
    /// samples, because sound moved onto a stream's timeline carries the whole
    /// buffer's duration as each sample's.
    ///
    /// - Parameter buffer: The sound.
    /// - Returns: The seconds.
    private static func seconds(of buffer: CapturedAudio) -> Double {
        guard let description = CMSampleBufferGetFormatDescription(buffer.sampleBuffer),
            let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
            format.mSampleRate > 0
        else { return 0 }
        return Double(CMSampleBufferGetNumSamples(buffer.sampleBuffer)) / format.mSampleRate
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
