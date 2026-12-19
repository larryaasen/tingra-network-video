//
//  VideoLayout.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import CoreVideo

/// How a received video frame's bytes are laid out, from its FourCC, and so
/// which planes it is staged into and which conversion reads them.
///
/// Asked for NDI's best native format (PLUGINS.md, Decision 67), a receiver
/// gets P216 or UYVY without alpha, and PA16 or UYVA with it. The 8-bit RGB
/// layouts are taken too, in case a sender's frames reach the receiver as they
/// are. Anything else is reported once and dropped.
enum VideoLayout: Equatable, Sendable {
    /// 8-bit 4:2:2 YCbCr, packed U Y V Y.
    case uyvy
    /// UYVY followed by an 8-bit alpha plane.
    case uyva
    /// 16-bit 4:2:2 YCbCr: a luma plane, then a plane of interleaved Cb, Cr.
    case p216
    /// P216 followed by a 16-bit alpha plane.
    case pa16
    /// 8-bit B G R A.
    case bgra
    /// 8-bit B G R and an unused byte.
    case bgrx
    /// 8-bit R G B A.
    case rgba
    /// 8-bit R G B and an unused byte.
    case rgbx

    /// The layout for a frame's FourCC, or nil for one this plug-in does not take.
    ///
    /// - Parameter fourCC: The frame's `FourCC`.
    init?(fourCC: NDIlib_FourCC_video_type_e) {
        switch fourCC {
        case NDIlib_FourCC_video_type_UYVY: self = .uyvy
        case NDIlib_FourCC_video_type_UYVA: self = .uyva
        case NDIlib_FourCC_video_type_P216: self = .p216
        case NDIlib_FourCC_video_type_PA16: self = .pa16
        case NDIlib_FourCC_video_type_BGRA: self = .bgra
        case NDIlib_FourCC_video_type_BGRX: self = .bgrx
        case NDIlib_FourCC_video_type_RGBA: self = .rgba
        case NDIlib_FourCC_video_type_RGBX: self = .rgbx
        default: return nil
        }
    }

    /// A FourCC's four characters, for the unsupported-format event.
    ///
    /// - Parameter fourCC: The FourCC's raw value.
    /// - Returns: The characters, low byte first.
    static func name(of fourCC: UInt32) -> String {
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: fourCC >> ($0 * 8)) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// One plane of a staged frame: an `IOSurface`-backed pixel buffer of a
    /// one- or two-component format the GPU reads as a texture.
    struct Plane: Hashable, Sendable {
        /// The staging buffer's Core Video format.
        let pixelFormat: OSType
        /// The plane's width in its own elements.
        let width: Int
        /// The plane's height in rows.
        let height: Int
        /// Where the plane starts in NDI's frame, in bytes.
        let offset: Int
        /// The distance between the plane's rows in NDI's frame, in bytes.
        let sourceBytesPerRow: Int
        /// The bytes one row of the plane holds.
        let rowBytes: Int
    }

    /// The planes NDI's frame holds, for a frame of the given size and stride.
    ///
    /// The layouts follow NDI's frame-types documentation
    /// (https://docs.ndi.video/all/developing-with-ndi/sdk/frame-types): P216's
    /// Cb, Cr plane starts `stride × height` bytes in, with the same stride, and
    /// PA16's alpha plane follows it with the same stride again. UYVA's 8-bit
    /// alpha plane follows the UYVY rows, one byte a pixel.
    ///
    /// - Parameters:
    ///   - width: The frame's width in pixels.
    ///   - height: The frame's height in rows.
    ///   - stride: NDI's `line_stride_in_bytes`, or 0 for a packed frame.
    /// - Returns: The planes, in the order the conversion binds them.
    func planes(width: Int, height: Int, stride: Int) -> [Plane] {
        switch self {
        case .uyvy, .uyva:
            let rowBytes = width * 2
            let lineStride = stride > 0 ? stride : rowBytes
            var planes = [
                Plane(
                    pixelFormat: kCVPixelFormatType_TwoComponent8, width: width, height: height, offset: 0,
                    sourceBytesPerRow: lineStride, rowBytes: rowBytes)
            ]
            if self == .uyva {
                planes.append(
                    Plane(
                        pixelFormat: kCVPixelFormatType_OneComponent8, width: width, height: height,
                        offset: lineStride * height, sourceBytesPerRow: width, rowBytes: width))
            }
            return planes
        case .p216, .pa16:
            let rowBytes = width * 2
            let lineStride = stride > 0 ? stride : rowBytes
            var planes = [
                Plane(
                    pixelFormat: kCVPixelFormatType_OneComponent16, width: width, height: height, offset: 0,
                    sourceBytesPerRow: lineStride, rowBytes: rowBytes),
                Plane(
                    pixelFormat: kCVPixelFormatType_TwoComponent16, width: width / 2, height: height,
                    offset: lineStride * height, sourceBytesPerRow: lineStride, rowBytes: rowBytes),
            ]
            if self == .pa16 {
                planes.append(
                    Plane(
                        pixelFormat: kCVPixelFormatType_OneComponent16, width: width, height: height,
                        offset: lineStride * height * 2, sourceBytesPerRow: lineStride, rowBytes: rowBytes))
            }
            return planes
        case .bgra, .bgrx, .rgba, .rgbx:
            let rowBytes = width * 4
            return [
                Plane(
                    pixelFormat: kCVPixelFormatType_32BGRA, width: width, height: height, offset: 0,
                    sourceBytesPerRow: stride > 0 ? stride : rowBytes, rowBytes: rowBytes)
            ]
        }
    }

    /// The total bytes NDI's frame must hold for these planes.
    ///
    /// - Parameter planes: The planes from ``planes(width:height:stride:)``.
    /// - Returns: The end of the last plane's last row.
    static func requiredBytes(for planes: [Plane]) -> Int {
        planes.map { $0.offset + $0.sourceBytesPerRow * ($0.height - 1) + $0.rowBytes }.max() ?? 0
    }

    /// The conversion family the GPU runs for this layout.
    var family: ConversionParameters.Family {
        switch self {
        case .uyvy, .uyva: .packed422
        case .p216, .pa16: .semiPlanar422
        case .bgra, .bgrx, .rgba, .rgbx: .rgb
        }
    }

    /// Whether the layout carries alpha the conversion should read.
    var hasAlpha: Bool {
        switch self {
        case .uyva, .pa16, .bgra, .rgba: true
        case .uyvy, .p216, .bgrx, .rgbx: false
        }
    }

    /// Whether the 8-bit RGB bytes are in R G B order and need red and blue
    /// swapped when read as B G R A.
    var swapsRedAndBlue: Bool {
        self == .rgba || self == .rgbx
    }

    /// Whether luma and chroma are 16-bit.
    var isSixteenBit: Bool {
        self == .p216 || self == .pa16
    }
}
