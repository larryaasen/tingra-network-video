//
//  FrameConverter.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CoreVideo
import Foundation
import Metal

/// Why a frame could not be staged or converted, each saying what went wrong.
enum FrameConversionError: Error, Equatable, CustomStringConvertible {
    /// The Mac offered no Metal device.
    case noMetalDevice
    /// The conversion shader did not compile.
    case shaderUnavailable(String)
    /// Core Video could not make a pool or a buffer from one.
    case pixelBufferUnavailable(CVReturn)
    /// Core Video could not wrap a buffer as a Metal texture.
    case textureUnavailable(CVReturn)
    /// Metal could not make a command buffer or encoder.
    case commandUnavailable
    /// The GPU did not finish the conversion.
    case gpu(String)

    /// The developer-facing message: what went wrong.
    var description: String {
        switch self {
        case .noMetalDevice:
            "No Metal device is available to convert received video."
        case .shaderUnavailable(let reason):
            "The video conversion shader did not compile: \(reason)"
        case .pixelBufferUnavailable(let status):
            "Core Video could not provide a pixel buffer for received video (status \(status))."
        case .textureUnavailable(let status):
            "Core Video could not wrap received video as a Metal texture (status \(status))."
        case .commandUnavailable:
            "Metal could not encode the video conversion."
        case .gpu(let reason):
            "The GPU did not finish converting received video: \(reason)"
        }
    }

    /// A stable machine-readable reason for event params.
    var reason: String {
        switch self {
        case .noMetalDevice: "noMetalDevice"
        case .shaderUnavailable: "shaderUnavailable"
        case .pixelBufferUnavailable: "pixelBuffer"
        case .textureUnavailable: "texture"
        case .commandUnavailable: "command"
        case .gpu: "gpu"
        }
    }
}

/// A received frame's bytes, copied out of NDI's frame into `IOSurface`-backed
/// staging buffers so NDI's frame can be freed at once (PLUGINS.md,
/// Decision 61). Lives on the receive thread that staged it.
struct StagedFrame {
    /// The layout the planes hold.
    let layout: VideoLayout
    /// The frame's width in pixels.
    let width: Int
    /// The frame's height in rows.
    let height: Int
    /// How the pixels are coded.
    let color: VideoColorInfo
    /// One buffer per plane, in ``VideoLayout/planes(width:height:stride:)`` order.
    let planes: [CVPixelBuffer]
}

/// Converts received frames to the working format on the GPU: `IOSurface`-backed
/// 32BGRA, SDR, tagged BT.709 (PLUGINS.md, Decision 67; Tingra's ARCHITECTURE.md,
/// "Color and pixel format conventions").
///
/// One converter belongs to one input's receive thread, which stages a frame,
/// frees NDI's copy, and converts it; nothing here crosses threads. It keeps a
/// pool per staging plane and one for its output, all remade when the frame's
/// size or layout changes.
final class FrameConverter {
    /// The GPU.
    private let device: any MTLDevice

    /// Where conversions are encoded.
    private let queue: any MTLCommandQueue

    /// The compiled conversion kernel.
    private let pipeline: any MTLComputePipelineState

    /// Wraps pixel buffers as Metal textures without copying.
    private let textureCache: CVMetalTextureCache

    /// The staging pools, keyed by plane, for ``poolSignature``.
    private var stagingPools: [VideoLayout.Plane: CVPixelBufferPool] = [:]

    /// The output pool, for ``poolSignature``.
    private var outputPool: CVPixelBufferPool?

    /// The layout and size the pools were made for.
    private var poolSignature: PoolSignature?

    /// What the pools depend on.
    private struct PoolSignature: Equatable {
        /// The frame's layout.
        let layout: VideoLayout
        /// The frame's width.
        let width: Int
        /// The frame's height.
        let height: Int
    }

    /// Makes the GPU objects and compiles the conversion.
    ///
    /// - Throws: A ``FrameConversionError`` when Metal is unavailable.
    init() throws(FrameConversionError) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw .noMetalDevice }
        guard let queue = device.makeCommandQueue() else { throw .commandUnavailable }
        let pipeline: any MTLComputePipelineState
        do {
            let library = try device.makeLibrary(source: ConversionShader.source, options: nil)
            guard let function = library.makeFunction(name: ConversionShader.functionName) else {
                throw FrameConversionError.shaderUnavailable("no function named \(ConversionShader.functionName)")
            }
            pipeline = try device.makeComputePipelineState(function: function)
        } catch let error as FrameConversionError {
            throw error
        } catch {
            throw .shaderUnavailable(String(describing: error))
        }
        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else { throw .textureUnavailable(status) }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.textureCache = cache
    }

    /// Copies a frame's bytes into staging buffers, row by row.
    ///
    /// - Parameters:
    ///   - layout: The frame's layout.
    ///   - width: The frame's width in pixels.
    ///   - height: The frame's height in rows.
    ///   - stride: NDI's line stride in bytes, or 0 for packed.
    ///   - data: NDI's frame bytes, read only during this call.
    ///   - color: How the pixels are coded.
    /// - Returns: The staged frame.
    /// - Throws: A ``FrameConversionError`` when a staging buffer is unavailable.
    func stage(
        layout: VideoLayout,
        width: Int,
        height: Int,
        stride: Int,
        data: UnsafeRawPointer,
        color: VideoColorInfo
    ) throws(FrameConversionError) -> StagedFrame {
        preparePools(for: PoolSignature(layout: layout, width: width, height: height))
        var buffers: [CVPixelBuffer] = []
        for plane in layout.planes(width: width, height: height, stride: stride) {
            let buffer = try Self.makeBuffer(from: stagingPool(for: plane))
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let destination = CVPixelBufferGetBaseAddress(buffer) else {
                throw .pixelBufferUnavailable(kCVReturnInvalidPixelBufferAttributes)
            }
            let destinationBytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let rowBytes = min(plane.rowBytes, destinationBytesPerRow)
            for row in 0..<plane.height {
                (destination + row * destinationBytesPerRow).copyMemory(
                    from: data + plane.offset + row * plane.sourceBytesPerRow, byteCount: rowBytes)
            }
            buffers.append(buffer)
        }
        return StagedFrame(layout: layout, width: width, height: height, color: color, planes: buffers)
    }

    /// Converts a staged frame to the working format on the GPU, waiting for it.
    ///
    /// - Parameter staged: The frame from ``stage(layout:width:height:stride:data:color:)``.
    /// - Returns: An `IOSurface`-backed 32BGRA buffer tagged BT.709.
    /// - Throws: A ``FrameConversionError`` when a buffer, texture, or the GPU is unavailable.
    func convert(_ staged: StagedFrame) throws(FrameConversionError) -> CVPixelBuffer {
        preparePools(for: PoolSignature(layout: staged.layout, width: staged.width, height: staged.height))
        let output = try Self.makeBuffer(
            from: outputPoolForCurrentSignature(width: staged.width, height: staged.height))
        let planeFormats = staged.layout.planes(width: staged.width, height: staged.height, stride: 0)
        var held: [CVMetalTexture] = []
        var textures: [any MTLTexture] = []
        for (buffer, plane) in zip(staged.planes, planeFormats) {
            let (wrapper, texture) = try makeTexture(
                buffer, format: Self.metalFormat(for: plane.pixelFormat), width: plane.width, height: plane.height,
                usage: .shaderRead)
            held.append(wrapper)
            textures.append(texture)
        }
        let (outputWrapper, outputTexture) = try makeTexture(
            output, format: .bgra8Unorm, width: staged.width, height: staged.height, usage: [.shaderRead, .shaderWrite])
        held.append(outputWrapper)
        guard let firstTexture = textures.first,
            let commandBuffer = queue.makeCommandBuffer(),
            let encoder = commandBuffer.makeComputeCommandEncoder()
        else { throw .commandUnavailable }
        var parameters = ConversionParameters(layout: staged.layout, color: staged.color)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(firstTexture, index: 0)
        encoder.setTexture(staged.layout.family == .semiPlanar422 ? textures[1] : firstTexture, index: 1)
        encoder.setTexture(alphaTexture(in: textures, layout: staged.layout) ?? firstTexture, index: 2)
        encoder.setTexture(outputTexture, index: 3)
        encoder.setBytes(&parameters, length: MemoryLayout<ConversionParameters>.stride, index: 0)
        encoder.dispatchThreads(
            MTLSize(width: staged.width, height: staged.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        withExtendedLifetime(held) {}
        guard commandBuffer.status == .completed else {
            throw .gpu(commandBuffer.error.map { String(describing: $0) } ?? "status \(commandBuffer.status.rawValue)")
        }
        Self.tagBT709(output)
        return output
    }

    /// The texture of the alpha plane, when the layout has one in a plane of its own.
    ///
    /// - Parameters:
    ///   - textures: The plane textures, in plane order.
    ///   - layout: The frame's layout.
    /// - Returns: The alpha plane's texture, or nil.
    private func alphaTexture(in textures: [any MTLTexture], layout: VideoLayout) -> (any MTLTexture)? {
        switch layout {
        case .uyva: textures.count > 1 ? textures[1] : nil
        case .pa16: textures.count > 2 ? textures[2] : nil
        default: nil
        }
    }

    /// Forgets the pools when the frame's layout or size changed.
    ///
    /// - Parameter signature: The frame's layout and size.
    private func preparePools(for signature: PoolSignature) {
        guard signature != poolSignature else { return }
        stagingPools = [:]
        outputPool = nil
        poolSignature = signature
    }

    /// The staging pool for a plane, made on first use.
    ///
    /// - Parameter plane: The plane.
    /// - Returns: The pool.
    /// - Throws: A ``FrameConversionError`` when Core Video refuses.
    private func stagingPool(for plane: VideoLayout.Plane) throws(FrameConversionError) -> CVPixelBufferPool {
        if let pool = stagingPools[plane] { return pool }
        let pool = try Self.makePool(format: plane.pixelFormat, width: plane.width, height: plane.height)
        stagingPools[plane] = pool
        return pool
    }

    /// The output pool, made on first use.
    ///
    /// - Parameters:
    ///   - width: The frame's width.
    ///   - height: The frame's height.
    /// - Returns: The pool.
    /// - Throws: A ``FrameConversionError`` when Core Video refuses.
    private func outputPoolForCurrentSignature(width: Int, height: Int) throws(FrameConversionError)
        -> CVPixelBufferPool
    {
        if let outputPool { return outputPool }
        let pool = try Self.makePool(format: kCVPixelFormatType_32BGRA, width: width, height: height)
        outputPool = pool
        return pool
    }

    /// Makes an `IOSurface`-backed, Metal-compatible pool.
    ///
    /// - Parameters:
    ///   - format: The buffers' Core Video format.
    ///   - width: The buffers' width.
    ///   - height: The buffers' height.
    /// - Returns: The pool.
    /// - Throws: A ``FrameConversionError`` when Core Video refuses.
    static func makePool(format: OSType, width: Int, height: Int) throws(FrameConversionError)
        -> CVPixelBufferPool
    {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else { throw .pixelBufferUnavailable(status) }
        return pool
    }

    /// Takes a buffer from a pool.
    ///
    /// - Parameter pool: The pool.
    /// - Returns: The buffer.
    /// - Throws: A ``FrameConversionError`` when Core Video refuses.
    static func makeBuffer(from pool: CVPixelBufferPool) throws(FrameConversionError) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw .pixelBufferUnavailable(status) }
        return buffer
    }

    /// Wraps a pixel buffer as a Metal texture without copying.
    ///
    /// - Parameters:
    ///   - buffer: The buffer.
    ///   - format: The texture's pixel format.
    ///   - width: The texture's width.
    ///   - height: The texture's height.
    ///   - usage: How the kernel uses it.
    /// - Returns: The Core Video wrapper, which must outlive the GPU's use, and the texture.
    /// - Throws: A ``FrameConversionError`` when Core Video refuses.
    private func makeTexture(
        _ buffer: CVPixelBuffer,
        format: MTLPixelFormat,
        width: Int,
        height: Int,
        usage: MTLTextureUsage
    ) throws(FrameConversionError) -> (CVMetalTexture, any MTLTexture) {
        let attributes = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        var wrapper: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, buffer, attributes, format, width, height, 0, &wrapper)
        guard status == kCVReturnSuccess, let wrapper, let texture = CVMetalTextureGetTexture(wrapper) else {
            throw .textureUnavailable(status)
        }
        return (wrapper, texture)
    }

    /// The Metal format a staging plane is read as.
    ///
    /// - Parameter pixelFormat: The plane's Core Video format.
    /// - Returns: The matching texture format.
    static func metalFormat(for pixelFormat: OSType) -> MTLPixelFormat {
        switch pixelFormat {
        case kCVPixelFormatType_OneComponent8: .r8Unorm
        case kCVPixelFormatType_TwoComponent8: .rg8Unorm
        case kCVPixelFormatType_OneComponent16: .r16Unorm
        case kCVPixelFormatType_TwoComponent16: .rg16Unorm
        default: .bgra8Unorm
        }
    }

    /// Tags a working-format buffer BT.709 throughout, so no later stage guesses.
    ///
    /// - Parameter buffer: The converted buffer.
    static func tagBT709(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(
            buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(
            buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(
            buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }
}
