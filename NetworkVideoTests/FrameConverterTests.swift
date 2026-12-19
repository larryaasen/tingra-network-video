//
//  FrameConverterTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CoreVideo
import Foundation
import IOSurface
import Testing
import TingraPlugInKit

/// The GPU conversion to the working format, on synthetic frames.
@Suite("Frame conversion", .serialized)
struct FrameConverterTests {
    /// The converted pixel at a position, as (blue, green, red, alpha) bytes.
    ///
    /// - Parameters:
    ///   - buffer: A converted 32BGRA buffer.
    ///   - x: The column.
    ///   - y: The row.
    /// - Returns: The pixel's bytes.
    private func pixel(_ buffer: CVPixelBuffer, x: Int, y: Int) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let row = base + y * CVPixelBufferGetBytesPerRow(buffer)
        return (0..<4).map { row.load(fromByteOffset: x * 4 + $0, as: UInt8.self) }
    }

    /// Converts a frame's bytes.
    ///
    /// - Parameters:
    ///   - bytes: The frame as NDI lays it out.
    ///   - layout: Its layout.
    ///   - width: Its width.
    ///   - height: Its height.
    ///   - color: Its coding.
    /// - Returns: The converted buffer.
    private func convert(
        _ bytes: [UInt8], layout: VideoLayout, width: Int, height: Int, color: VideoColorInfo = .bt709
    ) throws -> CVPixelBuffer {
        let converter = try FrameConverter()
        let staged = try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw FrameConversionError.commandUnavailable }
            return try converter.stage(
                layout: layout, width: width, height: height, stride: 0, data: base, color: color)
        }
        return try converter.convert(staged)
    }

    /// A UYVY frame of one color.
    ///
    /// - Parameters:
    ///   - y: The luma code.
    ///   - cb: The blue-difference code.
    ///   - cr: The red-difference code.
    ///   - width: The width, even.
    ///   - height: The height.
    /// - Returns: The bytes.
    private func uyvy(y: UInt8, cb: UInt8, cr: UInt8, width: Int, height: Int) -> [UInt8] {
        Array(repeating: [cb, y, cr, y], count: width / 2 * height).flatMap { $0 }
    }

    /// A P216 frame of one gray level.
    ///
    /// - Parameters:
    ///   - y: The 16-bit luma code.
    ///   - width: The width, even.
    ///   - height: The height.
    /// - Returns: The bytes, little-endian.
    private func p216Gray(y: UInt16, width: Int, height: Int) -> [UInt8] {
        let luma = Array(repeating: y, count: width * height)
        let chroma = Array(repeating: UInt16(32768), count: width * height)
        return (luma + chroma).flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
    }

    /// The PQ code of a light level.
    ///
    /// - Parameter nits: The light level in candelas per square meter.
    /// - Returns: The normalized PQ code.
    private func pqCode(nits: Double) -> Double {
        let m1 = 0.1593017578125
        let m2 = 78.84375
        let c1 = 0.8359375
        let c2 = 18.8515625
        let c3 = 18.6875
        let y = pow(nits / 10000, m1)
        return pow((c1 + c2 * y) / (1 + c3 * y), m2)
    }

    @Test("Video-range white, black, and mid gray come out full range")
    func uyvyGrays() throws {
        let white = try convert(uyvy(y: 235, cb: 128, cr: 128, width: 4, height: 2), layout: .uyvy, width: 4, height: 2)
        #expect(pixel(white, x: 1, y: 1) == [255, 255, 255, 255])
        let black = try convert(uyvy(y: 16, cb: 128, cr: 128, width: 4, height: 2), layout: .uyvy, width: 4, height: 2)
        #expect(pixel(black, x: 0, y: 0) == [0, 0, 0, 255])
        let gray = try convert(uyvy(y: 126, cb: 128, cr: 128, width: 4, height: 2), layout: .uyvy, width: 4, height: 2)
        let value = pixel(gray, x: 2, y: 0)
        #expect(value[0] == value[1] && value[1] == value[2])
        #expect((127...129).contains(Int(value[0])))
    }

    @Test("BT.709 red decodes to red")
    func uyvyRed() throws {
        // BT.709 video-range codes for full red: Y 63, Cb 102, Cr 240.
        let red = try convert(uyvy(y: 63, cb: 102, cr: 240, width: 2, height: 2), layout: .uyvy, width: 2, height: 2)
        let value = pixel(red, x: 0, y: 0)
        #expect(value[2] >= 250)
        #expect(value[1] <= 5 && value[0] <= 5)
    }

    @Test("16-bit P216 white and black come out full range")
    func p216Grays() throws {
        let white = try convert(p216Gray(y: 60160, width: 4, height: 2), layout: .p216, width: 4, height: 2)
        #expect(pixel(white, x: 3, y: 1) == [255, 255, 255, 255])
        let black = try convert(p216Gray(y: 4096, width: 4, height: 2), layout: .p216, width: 4, height: 2)
        #expect(pixel(black, x: 0, y: 0) == [0, 0, 0, 255])
    }

    @Test("UYVA's alpha is read and premultiplied")
    func uyvaAlpha() throws {
        let width = 2
        let height = 2
        let bytes = uyvy(y: 235, cb: 128, cr: 128, width: width, height: height) + [UInt8](repeating: 128, count: 4)
        let frame = try convert(bytes, layout: .uyva, width: width, height: height)
        let value = pixel(frame, x: 1, y: 1)
        #expect(value[3] == 128)
        #expect((127...129).contains(Int(value[0])))
    }

    @Test("RGBA bytes come out as BGRA, and BGRX comes out opaque")
    func rgbOrders() throws {
        let rgba = try convert([255, 0, 0, 255], layout: .rgba, width: 1, height: 1)
        #expect(pixel(rgba, x: 0, y: 0) == [0, 0, 255, 255])
        let bgrx = try convert([10, 20, 30, 0], layout: .bgrx, width: 1, height: 1)
        #expect(pixel(bgrx, x: 0, y: 0) == [10, 20, 30, 255])
    }

    @Test("PQ at HDR reference white lands near SDR white without clipping")
    func pqReferenceWhite() throws {
        let code = pqCode(nits: 203)
        let y = UInt16((4096 + code * 56064).rounded())
        let frame = try convert(
            p216Gray(y: y, width: 2, height: 2), layout: .p216, width: 2, height: 2,
            color: VideoColorInfo(matrix: .bt2020, transfer: .pq, primaries: .bt2020))
        let value = pixel(frame, x: 0, y: 0)
        #expect((225...250).contains(Int(value[1])))
        #expect(value[0] == value[1] && value[1] == value[2])
    }

    @Test("PQ highlights compress toward SDR peak and keep their order")
    func pqHighlights() throws {
        let color = VideoColorInfo(matrix: .bt2020, transfer: .pq, primaries: .bt2020)
        let levels = [100.0, 203, 500, 1000].map { nits -> UInt8 in
            let y = UInt16((4096 + pqCode(nits: nits) * 56064).rounded())
            let frame = try? convert(
                p216Gray(y: y, width: 2, height: 2), layout: .p216, width: 2, height: 2, color: color)
            return frame.map { pixel($0, x: 0, y: 0)[1] } ?? 0
        }
        #expect(levels == levels.sorted())
        #expect(levels[3] >= 250)
        #expect(levels[0] > 0)
    }

    @Test("HLG's reference white, 75%, lands near SDR white")
    func hlgReferenceWhite() throws {
        let y = UInt16((4096 + 0.75 * 56064).rounded())
        let frame = try convert(
            p216Gray(y: y, width: 2, height: 2), layout: .p216, width: 2, height: 2,
            color: VideoColorInfo(matrix: .bt2020, transfer: .hlg, primaries: .bt2020))
        #expect((215...250).contains(Int(pixel(frame, x: 0, y: 0)[1])))
    }

    @Test("The output is IOSurface-backed 32BGRA tagged BT.709")
    func outputFormat() throws {
        let frame = try convert(uyvy(y: 126, cb: 128, cr: 128, width: 4, height: 2), layout: .uyvy, width: 4, height: 2)
        #expect(CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA)
        #expect(CVPixelBufferGetIOSurface(frame) != nil)
        #expect(CVPixelBufferGetWidth(frame) == 4 && CVPixelBufferGetHeight(frame) == 2)
        let primaries = CVBufferCopyAttachment(frame, kCVImageBufferColorPrimariesKey, nil) as? String
        let transfer = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
        let matrix = CVBufferCopyAttachment(frame, kCVImageBufferYCbCrMatrixKey, nil) as? String
        #expect(primaries == kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
        #expect(transfer == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        #expect(matrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
    }

    @Test("A converter keeps working when the frame size changes")
    func sizeChange() throws {
        let converter = try FrameConverter()
        for (width, height) in [(4, 2), (8, 4), (4, 2)] {
            let bytes = uyvy(y: 235, cb: 128, cr: 128, width: width, height: height)
            let staged = try bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { throw FrameConversionError.commandUnavailable }
                return try converter.stage(
                    layout: .uyvy, width: width, height: height, stride: 0, data: base, color: .bt709)
            }
            let frame = try converter.convert(staged)
            #expect(CVPixelBufferGetWidth(frame) == width)
            #expect(pixel(frame, x: width - 1, y: height - 1) == [255, 255, 255, 255])
        }
    }
}
