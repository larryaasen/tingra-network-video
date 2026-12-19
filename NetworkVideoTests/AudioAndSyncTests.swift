//
//  AudioAndSyncTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import AVFoundation
import CoreMedia
import Testing
import TingraPlugInKit

/// Received sound's level and format, and the receive buffer's timing.
@Suite("Audio and sync")
struct AudioAndSyncTests {
    /// Copies planar samples as NDI lays them out, channel after channel.
    ///
    /// - Parameters:
    ///   - channels: The samples per channel.
    ///   - stride: The bytes between channels.
    ///   - takesFullScale: Whether to keep full scale.
    /// - Returns: The copy.
    private func copy(_ channels: [[Float]], stride: Int? = nil, takesFullScale: Bool = false) -> ReceivedAudio? {
        let count = channels.first?.count ?? 0
        let strideBytes = stride ?? count * 4
        // A stride narrower than a channel overlaps the next one; size for the last channel's samples.
        let byteCount = max(strideBytes * channels.count, strideBytes * max(channels.count - 1, 0) + count * 4)
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for (index, samples) in channels.enumerated() {
            samples.withUnsafeBytes { source in
                for (offset, byte) in source.enumerated() { bytes[index * strideBytes + offset] = byte }
            }
        }
        return bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return ReceivedAudio.copy(
                from: base, channelCount: channels.count, sampleCount: count, channelStride: strideBytes,
                sampleRate: 48000, takesFullScale: takesFullScale)
        }
    }

    @Test("NDI's reference level, 1.0, arrives at −20 dBFS")
    func referenceLevel() throws {
        let audio = try #require(copy([[1.0, -1.0, 0.5], [0.25, 0, -0.5]]))
        #expect(audio.channels == [[0.1, -0.1, 0.05], [0.025, 0, -0.05]])
        #expect(audio.sampleCount == 3 && audio.sampleRate == 48000)
    }

    @Test("A full-scale sender's samples pass unchanged")
    func fullScale() throws {
        let audio = try #require(copy([[1.0, -0.5]], takesFullScale: true))
        #expect(audio.channels == [[1.0, -0.5]])
    }

    @Test("A channel stride wider than the samples is followed")
    func widerStride() throws {
        let audio = try #require(copy([[1, 2], [3, 4]], stride: 16))
        #expect(audio.channels == [[0.1, 0.2], [0.3, 0.4]])
    }

    @Test("An empty or malformed frame copies nothing")
    func malformed() {
        #expect(copy([]) == nil)
        #expect(copy([[]]) == nil)
        #expect(copy([[1, 2]], stride: 4) == nil)
    }

    @Test("Received sound becomes deinterleaved float32 at the sender's rate, stamped as given")
    func sampleBuffer() throws {
        let audio = ReceivedAudio(sampleRate: 44100, channels: [[0.1, 0.2, 0.3], [0.4, 0.5, 0.6]])
        let time = CMTime(value: 7, timescale: 2)
        let captured = try #require(audio.capturedAudio(at: time))
        #expect(captured.presentationTime == time)
        #expect(CMSampleBufferGetNumSamples(captured.sampleBuffer) == 3)
        let description = try #require(CMSampleBufferGetFormatDescription(captured.sampleBuffer))
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        #expect(format.sampleRate == 44100)
        #expect(format.channelCount == 2)
        #expect(format.commonFormat == .pcmFormatFloat32)
        #expect(!format.isInterleaved)
    }

    @Test("Without sender times, nothing is held")
    func noSenderTimes() {
        var buffer = ReceiveBuffer<Int, Int>()
        _ = buffer.receiveVideo(1, arrival: 10, senderTime: nil)
        _ = buffer.receiveAudio(2, arrival: 10, senderTime: nil)
        #expect(buffer.gap == nil)
        #expect(buffer.release(upTo: 10).count == 2)
    }

    @Test("Sound that arrives 20 ms ahead of its picture is held 20 ms")
    func soundEarly() throws {
        var buffer = ReceiveBuffer<Int, Int>()
        _ = buffer.receiveVideo(1, arrival: 100.020, senderTime: 50)
        _ = buffer.receiveAudio(2, arrival: 100.000, senderTime: 50)
        #expect(abs(buffer.audioDelay - 0.020) < 1e-9)
        #expect(buffer.videoDelay == 0)
        let next = try #require(buffer.nextRelease)
        #expect(abs(next - 100.020) < 1e-9)
        #expect(buffer.release(upTo: 100.019).isEmpty)
        #expect(buffer.release(upTo: 100.021).count == 2)
    }

    @Test("A picture that arrives ahead of its sound is held instead")
    func pictureEarly() {
        var buffer = ReceiveBuffer<Int, Int>()
        _ = buffer.receiveAudio(2, arrival: 100.030, senderTime: 50)
        _ = buffer.receiveVideo(1, arrival: 100.000, senderTime: 50)
        #expect(abs(buffer.videoDelay - 0.030) < 1e-9)
        #expect(buffer.audioDelay == 0)
    }

    @Test("A gap beyond the bound holds the early side for the bound only, and reports it once")
    func beyondBound() {
        var buffer = ReceiveBuffer<Int, Int>(bound: 0.1)
        #expect(buffer.receiveVideo(1, arrival: 100.250, senderTime: 50) == nil)
        let crossing = buffer.receiveAudio(2, arrival: 100.000, senderTime: 50)
        #expect(crossing == .exceeded(gap: 0.25))
        #expect(buffer.audioDelay == 0.1)
        #expect(buffer.receiveAudio(3, arrival: 100.010, senderTime: 50.010) == nil)
    }

    @Test("A gap back within the bound is reported")
    func backWithinBound() {
        var buffer = ReceiveBuffer<Int, Int>(bound: 0.1)
        _ = buffer.receiveVideo(1, arrival: 100.250, senderTime: 50)
        _ = buffer.receiveAudio(2, arrival: 100.000, senderTime: 50)
        var crossing: ReceiveBuffer<Int, Int>.BoundCrossing?
        for step in 1...60 where crossing == nil {
            crossing = buffer.receiveVideo(step, arrival: 200 + Double(step), senderTime: 150 + Double(step))
        }
        guard case .withinBound = crossing else {
            Issue.record("No return within the bound was reported")
            return
        }
        #expect(!buffer.isBeyondBound)
    }

    @Test("Items leave in release order, and a stream never overtakes itself")
    func releaseOrder() {
        var buffer = ReceiveBuffer<Int, Int>()
        _ = buffer.receiveVideo(1, arrival: 100.020, senderTime: 50)
        _ = buffer.receiveAudio(10, arrival: 100.000, senderTime: 49.999)
        _ = buffer.receiveAudio(11, arrival: 100.002, senderTime: nil)
        _ = buffer.receiveVideo(2, arrival: 100.025, senderTime: nil)
        let released = buffer.release(upTo: 101).map { item -> Int in
            switch item {
            case .video(let value): value
            case .audio(let value): value
            }
        }
        #expect(released == [10, 1, 11, 2])
    }

    @Test("Resetting forgets held items and measurements")
    func reset() {
        var buffer = ReceiveBuffer<Int, Int>()
        _ = buffer.receiveVideo(1, arrival: 100.020, senderTime: 50)
        _ = buffer.receiveAudio(2, arrival: 100.000, senderTime: 50)
        buffer.reset()
        #expect(buffer.gap == nil && buffer.nextRelease == nil)
    }
}
