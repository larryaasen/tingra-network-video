//
//  ReceivedAudio.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import AVFoundation
import Accelerate
import CoreMedia
import TingraPlugInKit

/// One received audio frame's samples, copied out of NDI's frame and brought to
/// Tingra's level, waiting in the receive buffer to be stamped and handed on.
struct ReceivedAudio: Equatable, Sendable {
    /// What a received sample is divided by: NDI puts a sample of 1.0 at its
    /// reference level with 20 dB of headroom above it, where Tingra puts full
    /// scale at 1.0, so 1.0 from NDI is −20 dBFS here (PLUGINS.md, Decision 61;
    /// the SMPTE row of https://docs.ndi.video/all/developing-with-ndi/sdk/frame-types).
    static let referenceLevelDivisor: Float = 10

    /// The sender's sample rate in hertz. Kept as sent; Tingra's mixer converts
    /// at its own intake, never here.
    let sampleRate: Double

    /// The samples, one array per channel, all the same length.
    let channels: [[Float]]

    /// The number of samples in each channel.
    var sampleCount: Int {
        channels.first?.count ?? 0
    }

    /// Copies NDI's planar float samples, dividing by ``referenceLevelDivisor``
    /// unless the sender sends full-scale samples (Decision 68).
    ///
    /// - Parameters:
    ///   - data: NDI's sample data, read only during this call.
    ///   - channelCount: The number of channels.
    ///   - sampleCount: The samples in each channel.
    ///   - channelStride: The bytes from one channel's first sample to the next's.
    ///   - sampleRate: The sender's sample rate.
    ///   - takesFullScale: Whether the samples are full scale and pass unchanged.
    /// - Returns: The copied samples, or nil when the frame is empty or malformed.
    static func copy(
        from data: UnsafeRawPointer,
        channelCount: Int,
        sampleCount: Int,
        channelStride: Int,
        sampleRate: Int,
        takesFullScale: Bool
    ) -> ReceivedAudio? {
        guard channelCount > 0, sampleCount > 0, sampleRate > 0,
            channelStride >= sampleCount * MemoryLayout<Float>.stride
        else { return nil }
        var scale: Float = takesFullScale ? 1 : 1 / referenceLevelDivisor
        let channels = (0..<channelCount).map { channel in
            let source = (data + channel * channelStride).assumingMemoryBound(to: Float.self)
            return [Float](unsafeUninitializedCapacity: sampleCount) { destination, initialized in
                if let base = destination.baseAddress {
                    vDSP_vsmul(source, 1, &scale, base, 1, vDSP_Length(sampleCount))
                }
                initialized = sampleCount
            }
        }
        return ReceivedAudio(sampleRate: Double(sampleRate), channels: channels)
    }

    /// The samples as pipeline audio: float32, deinterleaved, at the sender's
    /// rate, stamped with a master clock time.
    ///
    /// - Parameter time: The master clock time the buffer leaves the receive buffer.
    /// - Returns: The buffer, or nil when Core Media refuses it (that buffer is skipped).
    func capturedAudio(at time: CMTime) -> CapturedAudio? {
        let frames = AVAudioFrameCount(sampleCount)
        guard
            frames > 0,
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                channels: AVAudioChannelCount(channels.count), interleaved: false),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
            let channelData = buffer.floatChannelData
        else { return nil }
        buffer.frameLength = frames
        for (index, samples) in channels.enumerated() {
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                channelData[index].update(from: base, count: min(source.count, Int(frames)))
            }
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: time,
            decodeTimeStamp: .invalid
        )
        var sampleBufferOut: CMSampleBuffer?
        guard
            CMSampleBufferCreate(
                allocator: kCFAllocatorDefault,
                dataBuffer: nil,
                dataReady: false,
                makeDataReadyCallback: nil,
                refcon: nil,
                formatDescription: format.formatDescription,
                sampleCount: CMItemCount(frames),
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sampleBufferOut
            ) == noErr,
            let sampleBuffer = sampleBufferOut,
            CMSampleBufferSetDataBufferFromAudioBufferList(
                sampleBuffer,
                blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0,
                bufferList: buffer.audioBufferList
            ) == noErr
        else { return nil }
        return CapturedAudio(sampleBuffer: sampleBuffer)
    }
}
