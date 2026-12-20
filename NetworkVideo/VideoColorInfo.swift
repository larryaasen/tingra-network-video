//
//  VideoColorInfo.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

/// How a received frame's pixels are coded, read from the `ndi_color_info`
/// element NDI carries in a frame's metadata
/// (https://docs.ndi.video/all/developing-with-ndi/sdk/hdr).
///
/// The GPU conversion reads it to turn each frame into the working format,
/// SDR BT.709 (PLUGINS.md, Decision 67): BT.709 passes through, and PQ or HLG
/// is tone-mapped from its full bit depth. A frame with no `ndi_color_info`,
/// or an attribute missing from one, is treated as BT.709.
struct VideoColorInfo: Equatable, Sendable {
    /// The YCbCr matrix the pixels were coded with.
    enum Matrix: Equatable, Sendable {
        /// ITU-R BT.601.
        case bt601
        /// ITU-R BT.709.
        case bt709
        /// ITU-R BT.2020 non-constant luminance, which BT.2100 also uses.
        case bt2020

        /// The luma coefficients of red and blue (Kr, Kb).
        var coefficients: (red: Float, blue: Float) {
            switch self {
            case .bt601: (0.299, 0.114)
            case .bt709: (0.2126, 0.0722)
            case .bt2020: (0.2627, 0.0593)
            }
        }
    }

    /// The transfer function the pixels were coded with.
    enum Transfer: Equatable, Sendable {
        /// A standard-dynamic-range gamma (BT.601, BT.709, or BT.2020's).
        case sdr
        /// BT.2100 perceptual quantizer.
        case pq
        /// BT.2100 hybrid log-gamma.
        case hlg
    }

    /// The color primaries the pixels were coded with.
    enum Primaries: Equatable, Sendable {
        /// BT.709's primaries, which BT.601's are treated as.
        case bt709
        /// BT.2020's primaries, which BT.2100 also uses.
        case bt2020
    }

    /// The `ndi_color_info` element of a BT.709 frame, sent with the program's
    /// frames so a receiver need not guess from their size.
    static let bt709Metadata = #"<ndi_color_info transfer="bt_709" matrix="bt_709" primaries="bt_709"/>"#

    /// The YCbCr matrix.
    var matrix: Matrix

    /// The transfer function.
    var transfer: Transfer

    /// The primaries.
    var primaries: Primaries

    /// BT.709 throughout: the working format's own coding, and the default.
    static let bt709 = VideoColorInfo(matrix: .bt709, transfer: .sdr, primaries: .bt709)

    /// Whether the frame needs tone mapping to reach SDR.
    var isHDR: Bool {
        transfer != .sdr
    }

    /// Reads the color info from a frame's metadata.
    ///
    /// - Parameter metadata: The frame's XML metadata, or nil.
    /// - Returns: What `ndi_color_info` says, with BT.709 for anything it omits
    ///   or names in a way this plug-in does not know.
    static func parse(metadata: String?) -> VideoColorInfo {
        guard let metadata, let attributes = colorInfoAttributes(in: metadata) else { return .bt709 }
        var info = VideoColorInfo.bt709
        switch attributes["matrix"] {
        case "bt_601": info.matrix = .bt601
        case "bt_2020", "bt_2100": info.matrix = .bt2020
        default: break
        }
        switch attributes["transfer"] {
        case "bt_2100_pq": info.transfer = .pq
        case "bt_2100_hlg": info.transfer = .hlg
        default: break
        }
        switch attributes["primaries"] {
        case "bt_2020", "bt_2100": info.primaries = .bt2020
        default: break
        }
        return info
    }

    /// The attributes of the first `ndi_color_info` element, wherever it sits
    /// (alone, or inside an `ndi_metadata_group`).
    ///
    /// - Parameter metadata: The frame's XML metadata.
    /// - Returns: The attributes by name, or nil when there is no element.
    private static func colorInfoAttributes(in metadata: String) -> [String: String]? {
        guard let element = metadata.firstMatch(of: /<\s*ndi_color_info\b([^>]*)>/) else { return nil }
        var attributes: [String: String] = [:]
        for match in element.output.1.matches(of: /([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/) {
            let value = match.output.2 ?? match.output.3 ?? ""
            attributes[String(match.output.1)] = String(value)
        }
        return attributes
    }
}
