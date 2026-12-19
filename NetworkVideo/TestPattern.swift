//
//  TestPattern.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CoreVideo
import Darwin
import Foundation

/// What the test source shows and plays: seven 75% color bars with a white
/// stripe sweeping across them, so a frozen picture is easy to see, and a
/// steady 1 kHz tone at NDI's reference level.
///
/// Both follow the time they are asked for rather than a count of calls, so a
/// late or skipped tick never slows them down.
struct TestPattern {
    /// The picture's width in pixels.
    static let width = 1280

    /// The picture's height in pixels.
    static let height = 720

    /// The pictures per second.
    static let frameRate = 30

    /// The sound's sample rate in hertz.
    static let sampleRate = 48_000

    /// The tone's frequency in hertz.
    static let toneHertz = 1000

    /// The tone's peak, 20 dB below Tingra's full scale, which is NDI's
    /// reference level.
    static let tonePeak = 1 / AudioLevel.fullScaleInNDI

    /// The stripe's width in pixels.
    static let stripeWidth = 16

    /// How long the stripe takes to cross the picture, in seconds.
    private static let sweepSeconds = 4.0

    /// The bars, left to right, as opaque BGRA read as a little-endian number:
    /// white, yellow, cyan, green, magenta, red, and blue.
    static let bars: [UInt32] = [
        0xFFBF_BFBF, 0xFFBF_BF00, 0xFF00_BFBF, 0xFF00_BF00, 0xFFBF_00BF, 0xFFBF_0000, 0xFF00_00BF,
    ]

    /// One cycle of the tone.
    private static let toneCycle: [Float] = {
        let length = sampleRate / toneHertz
        return (0..<length).map { tonePeak * Float(sin(2 * .pi * Double($0) / Double(length))) }
    }()

    /// One row of the bars without the stripe; every row is the same.
    private static let barsRow: [UInt32] = (0..<width).map { bars[$0 * bars.count / width] }

    /// Where pictures come from.
    private let pool: CVPixelBufferPool

    /// The samples played so far, counted from time zero.
    private var playedSamples = 0

    /// Creates a pattern at its start.
    ///
    /// - Throws: A ``FrameConversionError`` when Core Video refuses a pool.
    init() throws(FrameConversionError) {
        pool = try FrameConverter.makePool(
            format: kCVPixelFormatType_32BGRA, width: Self.width, height: Self.height)
    }

    /// The left edge of the stripe at a time.
    ///
    /// - Parameter elapsed: The seconds since the pattern started.
    /// - Returns: The pixel column.
    static func stripeColumn(at elapsed: Double) -> Int {
        let position = (max(elapsed, 0) / sweepSeconds).truncatingRemainder(dividingBy: 1)
        return Int(position * Double(width - stripeWidth))
    }

    /// Draws the picture for a time.
    ///
    /// - Parameter elapsed: The seconds since the pattern started.
    /// - Returns: The picture, tagged BT.709.
    /// - Throws: A ``FrameConversionError`` when Core Video refuses a buffer.
    func picture(at elapsed: Double) throws(FrameConversionError) -> CVPixelBuffer {
        let buffer = try FrameConverter.makeBuffer(from: pool)
        let status = CVPixelBufferLockBaseAddress(buffer, [])
        guard status == kCVReturnSuccess else { throw .pixelBufferUnavailable(status) }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw .pixelBufferUnavailable(kCVReturnInvalidArgument)
        }
        var row = Self.barsRow
        let stripe = Self.stripeColumn(at: elapsed)
        row.replaceSubrange(stripe..<(stripe + Self.stripeWidth), with: repeatElement(.max, count: Self.stripeWidth))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        row.withUnsafeBytes { pixels in
            guard let source = pixels.baseAddress else { return }
            for line in 0..<Self.height {
                memcpy(base + line * bytesPerRow, source, pixels.count)
            }
        }
        FrameConverter.tagBT709(buffer)
        return buffer
    }

    /// The tone from where it last ended up to a time, in stereo. After a gap
    /// of more than a second, such as the Mac sleeping, it is the last second
    /// only.
    ///
    /// - Parameter elapsed: The seconds since the pattern started.
    /// - Returns: The sound, empty when there is none to add.
    mutating func sound(through elapsed: Double) -> ReceivedAudio {
        let end = max(Int((elapsed * Double(Self.sampleRate)).rounded()), playedSamples)
        let start = max(playedSamples, end - Self.sampleRate)
        playedSamples = end
        let samples = (start..<end).map { Self.toneCycle[$0 % Self.toneCycle.count] }
        return ReceivedAudio(sampleRate: Double(Self.sampleRate), channels: [samples, samples])
    }
}
