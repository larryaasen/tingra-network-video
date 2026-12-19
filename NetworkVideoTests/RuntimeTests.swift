//
//  RuntimeTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Foundation
import Testing
import TingraPlugInKit

/// Finding and loading NDI's runtime, without NDI installed.
@Suite("Runtime")
struct RuntimeTests {
    @Test("With no variable set, the runtime is looked for in /usr/local/lib only")
    func defaultPath() {
        #expect(NDIRuntime.candidatePaths(environment: [:]) == ["/usr/local/lib/libndi.dylib"])
    }

    @Test("The folder NDI's variable names is tried first")
    func environmentFolderFirst() {
        let paths = NDIRuntime.candidatePaths(environment: [NDIRuntime.folderVariable: "/opt/ndi/lib"])
        #expect(paths == ["/opt/ndi/lib/libndi.dylib", "/usr/local/lib/libndi.dylib"])
    }

    @Test("The variable is NDI 6's runtime folder variable")
    func variableName() {
        #expect(NDIRuntime.folderVariable == "NDI_RUNTIME_DIR_V6")
        #expect(NDIRuntime.libraryName == "libndi.dylib")
    }

    @Test("A variable naming the installed folder lists it once")
    func duplicateFolder() {
        let paths = NDIRuntime.candidatePaths(environment: [NDIRuntime.folderVariable: "/usr/local/lib/"])
        #expect(paths == ["/usr/local/lib/libndi.dylib"])
    }

    @Test("An empty variable is ignored")
    func emptyVariable() {
        let paths = NDIRuntime.candidatePaths(environment: [NDIRuntime.folderVariable: "  "])
        #expect(paths == ["/usr/local/lib/libndi.dylib"])
    }

    @Test("With no runtime anywhere, loading throws notInstalled naming every path searched")
    func notInstalled() {
        #expect(throws: NDIRuntimeError.notInstalled(searched: ["/usr/local/lib/libndi.dylib"])) {
            try NDIRuntime.load(environment: [:], fileExists: { _ in false })
        }
    }

    @Test("A file that is not a library throws unloadable, before the installed folder is tried")
    func notALibrary() throws {
        let folder = URL.temporaryDirectory.appending(
            path: "ndi-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("not a library".utf8).write(to: folder.appending(path: NDIRuntime.libraryName))
        do {
            _ = try NDIRuntime.load(environment: [NDIRuntime.folderVariable: folder.path(percentEncoded: false)])
            Issue.record("Loading a text file returned a runtime")
        } catch {
            #expect(error.reason == "unloadable")
        }
    }

    @Test("The missing-runtime message names the fix and NDI's site")
    func missingMessage() {
        let message = NDIRuntimeError.notInstalled(searched: ["/usr/local/lib/libndi.dylib"]).description
        #expect(message.contains("https://ndi.video"))
        #expect(message.contains("brew install --cask libndi"))
        #expect(message.contains("reopen Tingra"))
        #expect(message.contains("/usr/local/lib/libndi.dylib"))
    }

    @Test("Every runtime error has a distinct stable reason")
    func reasons() {
        let reasons = [
            NDIRuntimeError.notInstalled(searched: []).reason,
            NDIRuntimeError.unloadable(path: "p", reason: "r").reason,
            NDIRuntimeError.missingEntryPoint(path: "p").reason,
            NDIRuntimeError.refusedToLoad(path: "p").reason,
            NDIRuntimeError.unsupportedProcessor(path: "p").reason,
        ]
        #expect(Set(reasons).count == reasons.count)
    }

    @Test("Equal runtime errors compare equal, different ones do not")
    func equality() {
        #expect(NDIRuntimeError.missingEntryPoint(path: "a") == .missingEntryPoint(path: "a"))
        #expect(NDIRuntimeError.missingEntryPoint(path: "a") != .missingEntryPoint(path: "b"))
        #expect(NDIRuntimeError.missingEntryPoint(path: "a") != .refusedToLoad(path: "a"))
    }
}
