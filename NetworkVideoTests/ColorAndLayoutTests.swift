//
//  ColorAndLayoutTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import CoreVideo
import Testing
import TingraPlugInKit

/// Reading `ndi_color_info`, frame layouts, and the shader's parameters.
@Suite("Color and layout")
struct ColorAndLayoutTests {
    @Test("A frame with no metadata is BT.709")
    func noMetadata() {
        #expect(VideoColorInfo.parse(metadata: nil) == .bt709)
        #expect(VideoColorInfo.parse(metadata: "<ndi_other value=\"1\"/>") == .bt709)
    }

    @Test("PQ with BT.2020 primaries and matrix is read")
    func pq() {
        let info = VideoColorInfo.parse(
            metadata: #"<ndi_color_info primaries="bt_2020" transfer="bt_2100_pq" matrix="bt_2020" />"#)
        #expect(info == VideoColorInfo(matrix: .bt2020, transfer: .pq, primaries: .bt2020))
        #expect(info.isHDR)
    }

    @Test("HLG inside a metadata group, with single quotes, is read")
    func hlgInGroup() {
        let info = VideoColorInfo.parse(
            metadata:
                "<ndi_metadata_group><other/><ndi_color_info transfer='bt_2100_hlg' primaries='bt_2100' "
                + "matrix='bt_2100'/></ndi_metadata_group>")
        #expect(info == VideoColorInfo(matrix: .bt2020, transfer: .hlg, primaries: .bt2020))
    }

    @Test("Missing or unknown attributes take BT.709")
    func partialInfo() {
        let info = VideoColorInfo.parse(metadata: #"<ndi_color_info matrix="bt_601" transfer="unknown"/>"#)
        #expect(info == VideoColorInfo(matrix: .bt601, transfer: .sdr, primaries: .bt709))
        #expect(!info.isHDR)
    }

    @Test("Equal color infos compare equal, different ones do not")
    func colorEquality() {
        #expect(VideoColorInfo.bt709 == VideoColorInfo(matrix: .bt709, transfer: .sdr, primaries: .bt709))
        #expect(VideoColorInfo.bt709 != VideoColorInfo(matrix: .bt709, transfer: .pq, primaries: .bt709))
    }

    @Test("Each format NDI's best mode delivers maps to a layout, and others do not")
    func layouts() {
        #expect(VideoLayout(fourCC: NDIlib_FourCC_video_type_UYVY) == .uyvy)
        #expect(VideoLayout(fourCC: NDIlib_FourCC_video_type_UYVA) == .uyva)
        #expect(VideoLayout(fourCC: NDIlib_FourCC_video_type_P216) == .p216)
        #expect(VideoLayout(fourCC: NDIlib_FourCC_video_type_PA16) == .pa16)
        #expect(VideoLayout(fourCC: NDIlib_FourCC_video_type_BGRX) == .bgrx)
        #expect(VideoLayout(fourCC: NDIlib_FourCC_video_type_NV12) == nil)
    }

    @Test("A FourCC's name is its four characters")
    func fourCCName() {
        #expect(VideoLayout.name(of: UInt32(truncatingIfNeeded: NDIlib_FourCC_video_type_P216.rawValue)) == "P216")
    }

    @Test("P216's chroma plane follows the luma plane at the same stride")
    func p216Planes() {
        let planes = VideoLayout.p216.planes(width: 1920, height: 1080, stride: 4096)
        #expect(planes.count == 2)
        #expect(planes[0].pixelFormat == kCVPixelFormatType_OneComponent16)
        #expect(planes[0].offset == 0 && planes[0].sourceBytesPerRow == 4096 && planes[0].rowBytes == 3840)
        #expect(planes[1].pixelFormat == kCVPixelFormatType_TwoComponent16)
        #expect(planes[1].width == 960 && planes[1].offset == 4096 * 1080)
        #expect(VideoLayout.requiredBytes(for: planes) == 4096 * 1080 + 4096 * 1079 + 3840)
    }

    @Test("PA16's alpha plane follows the chroma plane")
    func pa16Planes() {
        let planes = VideoLayout.pa16.planes(width: 4, height: 2, stride: 0)
        #expect(planes.map(\.offset) == [0, 16, 32])
        #expect(planes[2].pixelFormat == kCVPixelFormatType_OneComponent16)
    }

    @Test("UYVY is one two-component plane; UYVA adds a packed 8-bit alpha plane")
    func uyvyPlanes() {
        #expect(VideoLayout.uyvy.planes(width: 8, height: 2, stride: 0).count == 1)
        let planes = VideoLayout.uyva.planes(width: 8, height: 2, stride: 20)
        #expect(planes[0].pixelFormat == kCVPixelFormatType_TwoComponent8)
        #expect(planes[0].sourceBytesPerRow == 20 && planes[0].rowBytes == 16)
        #expect(planes[1].offset == 40 && planes[1].sourceBytesPerRow == 8)
    }

    @Test("8-bit parameters stretch video range to full")
    func eightBitParameters() {
        let parameters = ConversionParameters(layout: .uyvy, color: .bt709)
        #expect(abs(parameters.lumaBlack - 16 / 255) < 1e-6)
        #expect(abs(parameters.lumaScale - 255 / 219) < 1e-6)
        #expect(abs(parameters.chromaCenter - 128 / 255) < 1e-6)
        #expect(parameters.redCoefficient == 0.2126 && parameters.blueCoefficient == 0.0722)
        #expect(parameters.family == 0 && parameters.hasAlpha == 0 && parameters.transfer == 0)
    }

    @Test("16-bit parameters use the 8-bit codes shifted up 8 bits")
    func sixteenBitParameters() {
        let parameters = ConversionParameters(
            layout: .pa16, color: VideoColorInfo(matrix: .bt2020, transfer: .hlg, primaries: .bt2020))
        #expect(abs(parameters.lumaBlack - 4096 / 65535) < 1e-6)
        #expect(abs(parameters.lumaScale - 65535 / 56064) < 1e-6)
        #expect(parameters.family == 1 && parameters.hasAlpha == 1)
        #expect(parameters.transfer == 2 && parameters.convertsPrimaries == 1)
        #expect(parameters.redCoefficient == 0.2627)
    }

    @Test("The shader's parameters are eleven 4-byte fields")
    func parameterLayout() {
        #expect(MemoryLayout<ConversionParameters>.size == 44)
    }

    @Test("RGBA swaps red and blue; BGRX carries no alpha")
    func rgbFlags() {
        #expect(ConversionParameters(layout: .rgba, color: .bt709).swapsRedAndBlue == 1)
        #expect(ConversionParameters(layout: .bgrx, color: .bt709).hasAlpha == 0)
        #expect(ConversionParameters(layout: .bgra, color: .bt709).family == 2)
    }
}
