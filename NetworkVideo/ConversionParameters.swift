//
//  ConversionParameters.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

/// What the GPU conversion needs to know about one frame, laid out exactly as
/// the shader's `ConversionParameters` struct: every field four bytes, in the
/// same order, so the bytes are handed over as they are.
struct ConversionParameters: Equatable, Sendable {
    /// Which kind of planes the shader reads.
    enum Family: UInt32, Sendable {
        /// One two-component 8-bit plane, U Y V Y as (chroma, luma) pairs.
        case packed422 = 0
        /// A 16-bit luma plane and a half-width 16-bit (Cb, Cr) plane.
        case semiPlanar422 = 1
        /// One 8-bit four-component plane.
        case rgb = 2
    }

    /// The transfer handling the shader applies, matching ``VideoColorInfo/Transfer``.
    enum TransferMode: UInt32, Sendable {
        /// SDR: passed through, or re-coded when only the primaries change.
        case sdr = 0
        /// PQ, tone-mapped to SDR.
        case pq = 1
        /// HLG, tone-mapped to SDR.
        case hlg = 2
    }

    /// ``Family``'s raw value.
    var family: UInt32
    /// 1 when an alpha plane is bound and read.
    var hasAlpha: UInt32
    /// 1 when 8-bit RGB bytes need red and blue swapped.
    var swapsRedAndBlue: UInt32
    /// ``TransferMode``'s raw value.
    var transfer: UInt32
    /// 1 when BT.2020 primaries are converted to BT.709's.
    var convertsPrimaries: UInt32
    /// The normalized code of video black for luma.
    var lumaBlack: Float
    /// The factor that stretches video-range luma to 0…1.
    var lumaScale: Float
    /// The normalized code of zero chroma.
    var chromaCenter: Float
    /// The factor that stretches video-range chroma to −0.5…0.5.
    var chromaScale: Float
    /// The matrix's red luma coefficient (Kr).
    var redCoefficient: Float
    /// The matrix's blue luma coefficient (Kb).
    var blueCoefficient: Float

    /// The parameters for a frame of a layout and a coding.
    ///
    /// YCbCr is read as video (limited) range, the range NDI's documentation
    /// gives for its 16-bit formats and the convention for 8-bit UYVY: luma
    /// from 16 to 235 and chroma from 16 to 240 at 8 bits, the same codes
    /// shifted up 8 bits at 16.
    ///
    /// - Parameters:
    ///   - layout: The frame's layout.
    ///   - color: The frame's color info.
    init(layout: VideoLayout, color: VideoColorInfo) {
        let maximum: Float = layout.isSixteenBit ? 65535 : 255
        let step: Float = layout.isSixteenBit ? 256 : 1
        let coefficients = color.matrix.coefficients
        family = layout.family.rawValue
        hasAlpha = layout.hasAlpha ? 1 : 0
        swapsRedAndBlue = layout.swapsRedAndBlue ? 1 : 0
        transfer = Self.mode(for: color.transfer).rawValue
        convertsPrimaries = color.primaries == .bt2020 ? 1 : 0
        lumaBlack = 16 * step / maximum
        lumaScale = maximum / (219 * step)
        chromaCenter = 128 * step / maximum
        chromaScale = maximum / (224 * step)
        redCoefficient = coefficients.red
        blueCoefficient = coefficients.blue
    }

    /// The shader's mode for a transfer function.
    ///
    /// - Parameter transfer: The frame's transfer function.
    /// - Returns: The matching mode.
    private static func mode(for transfer: VideoColorInfo.Transfer) -> TransferMode {
        switch transfer {
        case .sdr: .sdr
        case .pq: .pq
        case .hlg: .hlg
        }
    }
}
