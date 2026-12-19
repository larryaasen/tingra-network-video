//
//  ProgramSender.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import CoreVideo
import Foundation

/// What the sending thread needs from NDI's sender. A seam, so the thread is
/// tested without NDI.
///
/// A sender lives on the thread that made it and never leaves it, so it need
/// not be `Sendable`. It is freed when released.
protocol ProgramSender {
    /// The source's full name as NDI's finder lists it, `MACHINE (Source)`.
    var sourceName: String? { get }

    /// The receivers connected now.
    var connectionCount: Int { get }

    /// Where receivers say the source is now.
    var tally: SentTally { get }

    /// Hands NDI a frame to compress and send on its own threads, and returns
    /// once NDI is done with the frame before it. The picture's memory must
    /// stay valid until the next call to this or ``finishVideo()`` returns.
    ///
    /// - Parameter picture: The frame's pixels.
    func sendVideo(_ picture: ProgramPicture)

    /// Waits until NDI is done with the last frame.
    func finishVideo()

    /// Hands NDI sound, which it copies before returning.
    ///
    /// - Parameter audio: The sound, at NDI's level.
    func sendAudio(_ audio: SentAudio)
}

/// Where a sent source is, over every receiver: one may have it on program
/// while another has it on preview.
struct SentTally: Equatable, Sendable {
    /// Whether any receiver has it on program.
    var isOnProgram = false

    /// Whether any receiver has it on preview.
    var isOnPreview = false
}

/// A program frame's pixels, locked for reading for as long as this lives, so
/// NDI can read them after the send call returns.
///
/// It stays on the sending thread.
final class ProgramPicture {
    /// The first row.
    let baseAddress: UnsafeMutableRawPointer

    /// The width in pixels.
    let width: Int

    /// The height in pixels.
    let height: Int

    /// The bytes from one row to the next.
    let bytesPerRow: Int

    /// The buffer that owns the pixels.
    private let pixelBuffer: CVPixelBuffer

    /// Locks a frame's pixels.
    ///
    /// - Parameter pixelBuffer: The program frame.
    /// - Returns: Nil when the frame is not 8-bit BGRA, the program's format, or
    ///   cannot be read.
    init?(_ pixelBuffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess
        else { return nil }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
            return nil
        }
        self.pixelBuffer = pixelBuffer
        self.baseAddress = baseAddress
        width = CVPixelBufferGetWidth(pixelBuffer)
        height = CVPixelBufferGetHeight(pixelBuffer)
        bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    }

    /// Unlocks the pixels.
    deinit {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
    }
}

/// NDI's sender, made and freed on the sending thread.
final class NDISender: ProgramSender {
    /// NDI's function table.
    private let api: NDIlib_v6

    /// NDI's sender instance.
    private let instance: NDIlib_send_instance_t

    /// The program's frames per second, which NDI passes on to receivers.
    private let frameRate: Int

    /// The color tag sent with every frame. NDI may read it after the send call
    /// returns, so it lives as long as the sender.
    private let colorMetadata: UnsafeMutablePointer<CChar>?

    /// Makes a sender. NDI's own pacing is off for picture and sound, since the
    /// program tick already paces both, and its groups are left to NDI's own
    /// config file (Decision 64).
    ///
    /// - Parameters:
    ///   - api: NDI's function table.
    ///   - name: The source name receivers see after the computer's.
    ///   - frameRate: The program's frames per second.
    /// - Returns: Nil if NDI cannot send under the name; it allows each name
    ///   once on a computer.
    init?(api: NDIlib_v6, name: String, frameRate: Int) {
        guard let create = api.send_create else { return nil }
        let created = name.withCString { name in
            var settings = NDIlib_send_create_t(
                p_ndi_name: name, p_groups: nil, clock_video: false, clock_audio: false)
            return create(&settings)
        }
        guard let created else { return nil }
        self.api = api
        self.instance = created
        self.frameRate = frameRate
        self.colorMetadata = strdup(VideoColorInfo.bt709Metadata)
    }

    /// Frees NDI's sender, which first finishes any frame it still reads.
    deinit {
        api.send_destroy?(instance)
        free(colorMetadata)
    }

    /// The full name NDI gave the source.
    var sourceName: String? {
        api.send_get_source_name?(instance)?.pointee.p_ndi_name.map { String(cString: $0) }
    }

    /// The receivers connected, without waiting for any.
    var connectionCount: Int {
        Int(max(api.send_get_no_connections?(instance, 0) ?? 0, 0))
    }

    /// The tally of every receiver together, without waiting for a change.
    var tally: SentTally {
        var lamps = NDIlib_tally_t(on_program: false, on_preview: false)
        _ = api.send_get_tally?(instance, &lamps, 0)
        return SentTally(isOnProgram: lamps.on_program, isOnPreview: lamps.on_preview)
    }

    /// Sends a frame through NDI's asynchronous call, as opaque BGRX: the
    /// program has no transparency, and its bytes are laid out the same.
    func sendVideo(_ picture: ProgramPicture) {
        var frame = NDIlib_video_frame_v2_t()
        frame.xres = Int32(picture.width)
        frame.yres = Int32(picture.height)
        frame.FourCC = NDIlib_FourCC_video_type_BGRX
        frame.frame_rate_N = Int32(frameRate)
        frame.frame_rate_D = 1
        frame.frame_format_type = NDIlib_frame_format_type_progressive
        frame.timecode = NDIlib_send_timecode_synthesize
        frame.p_data = picture.baseAddress.assumingMemoryBound(to: UInt8.self)
        frame.line_stride_in_bytes = Int32(picture.bytesPerRow)
        frame.p_metadata = UnsafePointer(colorMetadata)
        api.send_send_video_async_v2?(instance, &frame)
    }

    /// Waits through NDI's asynchronous call with no frame.
    func finishVideo() {
        api.send_send_video_async_v2?(instance, nil)
    }

    /// Sends planar float sound.
    func sendAudio(_ audio: SentAudio) {
        var samples = audio.samples
        samples.withUnsafeMutableBytes { bytes in
            var frame = NDIlib_audio_frame_v3_t()
            frame.sample_rate = Int32(audio.sampleRate)
            frame.no_channels = Int32(audio.channelCount)
            frame.no_samples = Int32(audio.sampleCount)
            frame.timecode = NDIlib_send_timecode_synthesize
            frame.FourCC = NDIlib_FourCC_audio_type_FLTP
            frame.p_data = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
            frame.channel_stride_in_bytes = Int32(audio.channelStride)
            api.send_send_audio_v3?(instance, &frame)
        }
    }
}
