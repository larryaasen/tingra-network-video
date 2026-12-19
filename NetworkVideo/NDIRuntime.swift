//
//  NDIRuntime.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import Darwin
import Foundation

/// NDI's own runtime, loaded at activation rather than shipped or linked
/// (PLUGINS.md, Decision 58).
///
/// The bundle carries none of NDI's files. It opens `libndi.dylib` from the
/// folder NDI's runtime environment variable names, then from `/usr/local/lib`,
/// where NDI's installer (and Homebrew's `libndi` cask) puts it, and asks it for
/// its function table through `NDIlib_v6_load`. Every NDI call the plug-in
/// makes goes through that table, so nothing links against NDI.
struct NDIRuntime: Sendable {
    /// NDI's function table, copied from the one `NDIlib_v6_load` returned. Its
    /// entries point into the loaded library, which is never closed: a bundle
    /// stays loaded for the life of the process.
    let api: NDIlib_v6

    /// The path the library was loaded from.
    let path: String

    /// NDI's own version string, for the `runtime.loaded` event.
    let version: String

    /// The environment variable naming the folder that holds NDI's runtime
    /// (`NDILIB_REDIST_FOLDER` in NDI's headers).
    static let folderVariable = NDILIB_REDIST_FOLDER

    /// The runtime's file name (`NDILIB_LIBRARY_NAME` in NDI's headers).
    static let libraryName = NDILIB_LIBRARY_NAME

    /// Where NDI's installer puts the runtime when the variable is unset.
    static let installedFolder = "/usr/local/lib"

    /// Where an operator gets NDI's runtime, named in the missing-runtime error.
    static let downloadPage = "https://ndi.video"

    /// The paths to try, in order: the folder the environment names, if any,
    /// then NDI's installed folder. A path appears once.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The candidate library paths.
    static func candidatePaths(environment: [String: String]) -> [String] {
        var folders: [String] = []
        if let folder = environment[folderVariable]?.trimmingCharacters(in: .whitespaces), !folder.isEmpty {
            folders.append(folder)
        }
        folders.append(installedFolder)
        var paths: [String] = []
        for folder in folders {
            let path = URL(filePath: folder, directoryHint: .isDirectory).appending(path: libraryName).path(
                percentEncoded: false)
            if !paths.contains(path) {
                paths.append(path)
            }
        }
        return paths
    }

    /// Finds and loads NDI's runtime.
    ///
    /// - Parameters:
    ///   - environment: The process environment, read for NDI's folder variable.
    ///   - fileExists: Whether a file exists at a path; injected for tests.
    /// - Returns: The loaded runtime.
    /// - Throws: An ``NDIRuntimeError`` naming the cause and the fix.
    static func load(
        environment: [String: String],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws(NDIRuntimeError) -> NDIRuntime {
        let candidates = candidatePaths(environment: environment)
        guard let path = candidates.first(where: fileExists) else {
            throw .notInstalled(searched: candidates)
        }
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "no reason given"
            throw .unloadable(path: path, reason: reason)
        }
        guard let symbol = dlsym(handle, "NDIlib_v6_load") else {
            throw .missingEntryPoint(path: path)
        }
        typealias LoadFunction = @convention(c) () -> UnsafePointer<NDIlib_v6>?
        let load = unsafeBitCast(symbol, to: LoadFunction.self)
        guard let table = load() else {
            throw .refusedToLoad(path: path)
        }
        let api = table.pointee
        if let isSupported = api.is_supported_CPU, !isSupported() {
            throw .unsupportedProcessor(path: path)
        }
        guard let initialize = api.initialize, initialize() else {
            throw .refusedToLoad(path: path)
        }
        let version = api.version.flatMap { $0() }.map { String(cString: $0) } ?? "unknown"
        return NDIRuntime(api: api, path: path, version: version)
    }
}

/// Why NDI's runtime could not be loaded, each with the fix.
enum NDIRuntimeError: Error, Equatable, CustomStringConvertible {
    /// No runtime was found at any path searched.
    case notInstalled(searched: [String])
    /// A runtime was found but the dynamic loader refused it.
    case unloadable(path: String, reason: String)
    /// The library found has no `NDIlib_v6_load`, so it is not NDI 6's runtime.
    case missingEntryPoint(path: String)
    /// NDI's runtime loaded but declined to start.
    case refusedToLoad(path: String)
    /// NDI's runtime does not support this Mac's processor.
    case unsupportedProcessor(path: String)

    /// The operator-facing message: the cause, then the fix.
    var description: String {
        switch self {
        case .notInstalled(let searched):
            "NDI® runtime not found (looked for \(searched.joined(separator: ", "))). Install NDI's runtime from "
                + "\(NDIRuntime.downloadPage) or with `brew install --cask libndi`, then reopen Tingra."
        case .unloadable(let path, let reason):
            "NDI® runtime at \(path) could not be loaded: \(reason). Reinstall NDI's runtime from "
                + "\(NDIRuntime.downloadPage), then reopen Tingra."
        case .missingEntryPoint(let path):
            "The library at \(path) is not NDI® 6's runtime. Install the current runtime from "
                + "\(NDIRuntime.downloadPage), then reopen Tingra."
        case .refusedToLoad(let path):
            "NDI® runtime at \(path) declined to start. Reinstall the current runtime from "
                + "\(NDIRuntime.downloadPage), then reopen Tingra."
        case .unsupportedProcessor(let path):
            "NDI® runtime at \(path) does not support this Mac's processor. Install the current runtime from "
                + "\(NDIRuntime.downloadPage), then reopen Tingra."
        }
    }

    /// A stable machine-readable reason for the event's params.
    var reason: String {
        switch self {
        case .notInstalled: "notInstalled"
        case .unloadable: "unloadable"
        case .missingEntryPoint: "missingEntryPoint"
        case .refusedToLoad: "refusedToLoad"
        case .unsupportedProcessor: "unsupportedProcessor"
        }
    }
}
