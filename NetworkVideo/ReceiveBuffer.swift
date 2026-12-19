//
//  ReceiveBuffer.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

/// Keeps a source's picture with its sound (PLUGINS.md, Decision 61).
///
/// NDI sends video and audio as separate frames, and a picture passes through
/// NDI's codec where sound does not, so sound arrives about a frame ahead even
/// on one Mac (spike findings, row 9). Each stream's latency is measured as its
/// arrival on the master clock minus the sender's `timestamp`. The sender's
/// clock offset is the same for both streams, so it cancels in their
/// difference, which is how far apart picture and sound arrived. The early
/// stream is held that much longer, within ``bound``; the late one passes as it
/// is. Sender times are used for this alone and never become a PTS: a held item
/// is stamped when it leaves.
///
/// Generic over what it holds, so the timing is tested without frames.
struct ReceiveBuffer<Video, Audio> {
    /// The longest the early stream is held, in seconds (Decision 61, spike row 9).
    static var defaultBound: Double { 0.100 }

    /// How much of each new latency reading moves the estimate, so one late
    /// frame does not swing the delay.
    static var smoothing: Double { 0.125 }

    /// One item leaving the buffer.
    enum Released {
        /// A video item.
        case video(Video)
        /// An audio item.
        case audio(Audio)
    }

    /// A change in whether the gap fits the bound, for an event.
    enum BoundCrossing: Equatable {
        /// The gap grew past the bound; the early stream is held for the bound only.
        case exceeded(gap: Double)
        /// The gap is back within the bound.
        case withinBound(gap: Double)
    }

    /// The longest the early stream is held, in seconds.
    let bound: Double

    /// The smoothed video latency, in seconds, once one is measured.
    private(set) var videoLatency: Double?

    /// The smoothed audio latency, in seconds, once one is measured.
    private(set) var audioLatency: Double?

    /// Whether the last gap measured was larger than the bound.
    private(set) var isBeyondBound = false

    /// Video waiting to leave, in release order.
    private var pendingVideo: [(releaseAt: Double, item: Video)] = []

    /// Audio waiting to leave, in release order.
    private var pendingAudio: [(releaseAt: Double, item: Audio)] = []

    /// The last release time given to video, so video never overtakes itself.
    private var lastVideoRelease = -Double.infinity

    /// The last release time given to audio, so audio never overtakes itself.
    private var lastAudioRelease = -Double.infinity

    /// Creates an empty buffer.
    ///
    /// - Parameter bound: The longest the early stream is held, in seconds.
    init(bound: Double = Self.defaultBound) {
        self.bound = bound
    }

    /// How much later picture arrives than sound, in seconds: positive when
    /// sound is early, negative when picture is. Nil until both are measured.
    var gap: Double? {
        guard let videoLatency, let audioLatency else { return nil }
        return videoLatency - audioLatency
    }

    /// How long video is held now, in seconds.
    var videoDelay: Double {
        guard let gap else { return 0 }
        return min(max(-gap, 0), bound)
    }

    /// How long audio is held now, in seconds.
    var audioDelay: Double {
        guard let gap else { return 0 }
        return min(max(gap, 0), bound)
    }

    /// When the next held item is due, on the master clock in seconds, or nil
    /// when nothing is held.
    var nextRelease: Double? {
        [pendingVideo.first?.releaseAt, pendingAudio.first?.releaseAt].compactMap { $0 }.min()
    }

    /// Takes a video item.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - arrival: When it arrived, on the master clock in seconds.
    ///   - senderTime: The sender's `timestamp` in seconds, or nil when NDI has none.
    /// - Returns: A crossing of the bound, if this reading made one.
    mutating func receiveVideo(_ item: Video, arrival: Double, senderTime: Double?) -> BoundCrossing? {
        if let senderTime {
            videoLatency = Self.smoothed(videoLatency, arrival - senderTime)
        }
        let crossing = checkBound()
        let releaseAt = max(arrival + videoDelay, lastVideoRelease)
        lastVideoRelease = releaseAt
        pendingVideo.append((releaseAt, item))
        return crossing
    }

    /// Takes an audio item.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - arrival: When it arrived, on the master clock in seconds.
    ///   - senderTime: The sender's `timestamp` in seconds, or nil when NDI has none.
    /// - Returns: A crossing of the bound, if this reading made one.
    mutating func receiveAudio(_ item: Audio, arrival: Double, senderTime: Double?) -> BoundCrossing? {
        if let senderTime {
            audioLatency = Self.smoothed(audioLatency, arrival - senderTime)
        }
        let crossing = checkBound()
        let releaseAt = max(arrival + audioDelay, lastAudioRelease)
        lastAudioRelease = releaseAt
        pendingAudio.append((releaseAt, item))
        return crossing
    }

    /// Removes and returns every item due by a time, in release order.
    ///
    /// - Parameter now: The master clock time in seconds.
    /// - Returns: The due items.
    mutating func release(upTo now: Double) -> [Released] {
        var released: [(releaseAt: Double, item: Released)] = []
        while let first = pendingVideo.first, first.releaseAt <= now {
            released.append((first.releaseAt, .video(first.item)))
            pendingVideo.removeFirst()
        }
        while let first = pendingAudio.first, first.releaseAt <= now {
            released.append((first.releaseAt, .audio(first.item)))
            pendingAudio.removeFirst()
        }
        return released.sorted { $0.releaseAt < $1.releaseAt }.map(\.item)
    }

    /// Drops everything held and every measurement, for a new connection.
    mutating func reset() {
        self = ReceiveBuffer(bound: bound)
    }

    /// Updates ``isBeyondBound`` and says when it flipped.
    ///
    /// - Returns: The crossing, or nil when nothing changed.
    private mutating func checkBound() -> BoundCrossing? {
        guard let gap else { return nil }
        let beyond = abs(gap) > bound
        guard beyond != isBeyondBound else { return nil }
        isBeyondBound = beyond
        return beyond ? .exceeded(gap: gap) : .withinBound(gap: gap)
    }

    /// An exponentially smoothed estimate.
    ///
    /// - Parameters:
    ///   - estimate: The estimate so far, or nil.
    ///   - reading: The new reading.
    /// - Returns: The first reading, or the estimate moved toward the reading.
    private static func smoothed(_ estimate: Double?, _ reading: Double) -> Double {
        guard let estimate else { return reading }
        return estimate + smoothing * (reading - estimate)
    }
}
