//
//  SentAudio.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import AVFoundation
import Accelerate
import CoreMedia
import TingraPlugInKit

/// One program audio buffer as NDI takes it: 32-bit float, one channel after
/// another, at NDI's level.
struct SentAudio: Equatable, Sendable {
    /// The sample rate in hertz, kept as the program has it.
    let sampleRate: Int

    /// The number of channels.
    let channelCount: Int

    /// Every channel's samples, the first channel's, then the second's.
    let samples: [Float]

    /// The number of samples in each channel.
    var sampleCount: Int {
        channelCount > 0 ? samples.count / channelCount : 0
    }

    /// The bytes from one channel's first sample to the next channel's.
    var channelStride: Int {
        sampleCount * MemoryLayout<Float>.stride
    }

    /// Creates sound from samples already laid out.
    ///
    /// - Parameters:
    ///   - sampleRate: The sample rate in hertz.
    ///   - channelCount: The number of channels.
    ///   - samples: Every channel's samples, channel after channel.
    init(sampleRate: Int, channelCount: Int, samples: [Float]) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.samples = samples
    }

    /// Converts program audio: uncompressed sound in any sample format and
    /// layout, since a microphone can reach an output without passing the mixer.
    ///
    /// - Parameter audio: The program's buffer.
    /// - Returns: Nil when the buffer is empty or is not uncompressed sound.
    init?(_ audio: CapturedAudio) {
        let count = CMSampleBufferGetNumSamples(audio.sampleBuffer)
        guard count > 0,
            let description = CMSampleBufferGetFormatDescription(audio.sampleBuffer),
            CMFormatDescriptionGetMediaType(description) == kCMMediaType_Audio,
            CMFormatDescriptionGetMediaSubType(description) == kAudioFormatLinearPCM
        else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(count)
        guard
            CMSampleBufferCopyPCMDataIntoAudioBufferList(
                audio.sampleBuffer, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList) == noErr,
            let planar = Self.planarFloat(buffer),
            let channels = planar.floatChannelData
        else { return nil }
        let channelCount = Int(planar.format.channelCount)
        var scale = AudioLevel.fullScaleInNDI
        samples = [Float](unsafeUninitializedCapacity: channelCount * count) { destination, initialized in
            if let base = destination.baseAddress {
                for channel in 0..<channelCount {
                    vDSP_vsmul(channels[channel], 1, &scale, base + channel * count, 1, vDSP_Length(count))
                }
            }
            initialized = channelCount * count
        }
        self.channelCount = channelCount
        sampleRate = Int(format.sampleRate.rounded())
    }

    /// A buffer as 32-bit float, one channel after another, at its own rate.
    ///
    /// - Parameter buffer: Uncompressed sound.
    /// - Returns: The buffer itself when it already is, the converted one, or
    ///   nil when it cannot be converted.
    private static func planarFloat(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let format = buffer.format
        if format.commonFormat == .pcmFormatFloat32, !format.isInterleaved { return buffer }
        let planar =
            if let layout = format.channelLayout {
                AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channelLayout: layout)
            } else {
                AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: format.channelCount)
            }
        guard let planar,
            let converter = AVAudioConverter(from: format, to: planar),
            let converted = AVAudioPCMBuffer(pcmFormat: planar, frameCapacity: buffer.frameLength),
            (try? converter.convert(to: converted, from: buffer)) != nil,
            converted.frameLength == buffer.frameLength
        else { return nil }
        return converted
    }
}
