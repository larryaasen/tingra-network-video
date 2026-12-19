//
//  NetworkVideoPlugIn.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Foundation
import Synchronization
import TingraEventBus
import TingraPlugInKit

/// Tingra Network Video, the bundle's principal class: NDI® sources on the
/// local network as Tingra inputs (PLUGINS.md, Decisions 58–61, 69, and 70).
///
/// At activation it loads NDI's runtime, starts watching for a refused Local
/// Network permission, and waits up to a second for NDI's first list of
/// sources, registering each as a `network` input. A thread then waits on
/// NDI's change call for the life of the process, registering what arrives and
/// unregistering what leaves, each reported as `device.connected` or
/// `device.disconnected`. Without NDI's runtime it registers nothing, reports
/// an `error` event naming the fix, and stays loaded.
final class NetworkVideoPlugIn: BundledPlugIn {
    /// The plug-in's id, also its Info.plist's and its event domain.
    static let plugInID = PlugInID(rawValue: "com.moonwink.tingra.networkvideo")

    /// The event domain every event of the plug-in is reported in.
    static let eventDomain = EventDomain(plugInID.rawValue)

    /// The plug-in's id.
    let id = NetworkVideoPlugIn.plugInID

    /// The plug-in's name, which carries no NDI mark (Decision 58).
    let name = "Tingra Network Video"

    /// Loads NDI's runtime; injected for tests.
    private let loadRuntime: @Sendable () throws -> NDIRuntime

    /// Makes source discovery over a runtime; injected for tests.
    private let makeDiscovery: @Sendable (NDIRuntime) -> SourceDiscovery

    /// Whether to watch for a refused Local Network permission; off in tests.
    private let watchesLocalNetwork: Bool

    /// What stays alive for the life of the process once activated.
    private let running = Mutex<Running>(Running())

    /// What ``running`` holds.
    private struct Running {
        /// The source discovery thread's owner.
        var discovery: SourceDiscovery?
        /// The Local Network watch.
        var localNetwork: LocalNetworkMonitor?
        /// The task registering and unregistering inputs as sources change.
        var changes: Task<Void, Never>?
    }

    /// Creates the plug-in the way the bundle loader does.
    init() {
        self.loadRuntime = { try NDIRuntime.load(environment: ProcessInfo.processInfo.environment) }
        self.makeDiscovery = { runtime in
            SourceDiscovery { NDIFinder(api: runtime.api) }
        }
        self.watchesLocalNetwork = true
    }

    /// Creates the plug-in with its runtime and discovery supplied, for tests.
    ///
    /// - Parameters:
    ///   - loadRuntime: Loads NDI's runtime.
    ///   - makeDiscovery: Makes discovery over the runtime.
    init(
        loadRuntime: @escaping @Sendable () throws -> NDIRuntime,
        makeDiscovery: @escaping @Sendable (NDIRuntime) -> SourceDiscovery
    ) {
        self.loadRuntime = loadRuntime
        self.makeDiscovery = makeDiscovery
        self.watchesLocalNetwork = false
    }

    /// Loads NDI's runtime and registers the sources already on the network.
    ///
    /// Never throws: a missing runtime or a finder NDI cannot make is reported
    /// as an `error` event and leaves the plug-in loaded with nothing
    /// registered, so `tingra-cli plug-ins` still lists it.
    ///
    /// - Parameter context: The host's registries, bus, and clock.
    func activate(in context: PlugInContext) async throws {
        let eventBus = context.eventBus
        let runtime: NDIRuntime
        do {
            runtime = try loadRuntime()
        } catch {
            let runtimeError = error as? NDIRuntimeError
            eventBus.error(
                "runtime.missing", domain: Self.eventDomain,
                params: [
                    "reason": .string(runtimeError?.reason ?? "unknown"),
                    "message": .string(runtimeError?.description ?? String(describing: error)),
                    "url": .string(NDIRuntime.downloadPage),
                ])
            return
        }
        eventBus.event(
            "runtime.loaded", domain: Self.eventDomain,
            params: ["path": .string(runtime.path), "version": .string(runtime.version)])

        if watchesLocalNetwork {
            let monitor = LocalNetworkMonitor {
                eventBus.error(
                    "localNetwork.denied", domain: Self.eventDomain,
                    params: ["message": .string(LocalNetworkMonitor.refusalMessage)])
            }
            monitor.start()
            running.withLock { $0.localNetwork = monitor }
        }

        let discovery = makeDiscovery(runtime)
        guard let started = await discovery.start() else {
            eventBus.error(
                "finder.unavailable", domain: Self.eventDomain,
                params: [
                    "message": .string(
                        "NDI® could not start looking for sources, so none will appear. Reinstall NDI's runtime from "
                            + "\(NDIRuntime.downloadPage), then reopen Tingra.")
                ])
            return
        }
        let registrar = SourceRegistrar(
            inputs: context.inputs, eventBus: eventBus,
            makeInput: { NetworkInput(source: $0, runtime: runtime, clock: context.clock, eventBus: eventBus) })
        for source in started.initial {
            await registrar.discovered(source)
        }
        let changes = Task {
            for await change in started.changes {
                await registrar.apply(change)
            }
        }
        running.withLock {
            $0.discovery = discovery
            $0.changes = changes
        }
    }
}

/// Registers and unregisters inputs as sources come and go, and reports each
/// change the way Tingra's front ends expect (PLUGINS.md, "The contract the
/// plug-in must meet").
struct SourceRegistrar: Sendable {
    /// The host's input registry.
    let inputs: any InputRegistering

    /// The host's event bus.
    let eventBus: EventBus

    /// Makes the input for a source.
    let makeInput: @Sendable (NetworkSource) -> any Input

    /// Registers a source found during activation, which is present at launch
    /// rather than an arrival, so it is traced, not announced.
    ///
    /// - Parameter source: The source.
    func discovered(_ source: NetworkSource) async {
        guard await register(source) else { return }
        eventBus.trace(
            "input.discovered", domain: NetworkVideoPlugIn.eventDomain,
            params: Self.params(for: source))
    }

    /// Unregisters every source that left, then registers every one that arrived.
    ///
    /// - Parameter change: The change NDI's list made.
    func apply(_ change: SourceListChange) async {
        for source in change.departed {
            await inputs.unregister(source.inputID)
            eventBus.event(
                "device.disconnected", domain: NetworkVideoPlugIn.eventDomain, params: Self.params(for: source))
        }
        for source in change.arrived {
            guard await register(source) else { continue }
            eventBus.event("device.connected", domain: NetworkVideoPlugIn.eventDomain, params: Self.params(for: source))
        }
    }

    /// Registers a source's input, tracing a refusal rather than failing.
    ///
    /// - Parameter source: The source.
    /// - Returns: Whether the input was registered.
    private func register(_ source: NetworkSource) async -> Bool {
        do {
            try await inputs.register(makeInput(source))
            return true
        } catch {
            eventBus.trace(
                "input.register.skipped", domain: NetworkVideoPlugIn.eventDomain,
                params: [
                    "id": .string(source.inputID.rawValue),
                    "reason": .string(String(describing: error)),
                ])
            return false
        }
    }

    /// The params every source event carries: the contract's `kind`, `id`, and `name`.
    ///
    /// - Parameter source: The source.
    /// - Returns: The params.
    static func params(for source: NetworkSource) -> [String: EventValue] {
        [
            "kind": .string(InputKind.network.rawValue),
            "id": .string(source.inputID.rawValue),
            "name": .string(source.name),
        ]
    }
}
