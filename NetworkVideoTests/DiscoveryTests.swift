//
//  DiscoveryTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Network
import Testing
import TingraPlugInKit
import dnssd

/// Source lists, ids, and the discovery thread.
@Suite("Discovery")
struct DiscoveryTests {
    @Test("An input id is ndi: followed by the full source name")
    func inputID() {
        #expect(source("STUDIO-MAC (Camera 2)").inputID.rawValue == "ndi:STUDIO-MAC (Camera 2)")
    }

    @Test(
        "A source is shown with its own name first, and one not in NDI's form as it is",
        arguments: [
            ("STUDIO-MAC (Camera 2)", "Camera 2 (STUDIO-MAC)"),
            ("STUDIO-MAC.LOCAL (Camera (wide))", "Camera (wide) (STUDIO-MAC.LOCAL)"),
            ("STUDIO ()", "STUDIO ()"),
            (" (Camera)", " (Camera)"),
            ("Camera", "Camera"),
            ("STUDIO (Camera", "STUDIO (Camera"),
            ("", ""),
        ])
    func displayName(name: String, shown: String) {
        #expect(source(name).displayName == shown)
        #expect(source(name).inputID.rawValue == "ndi:" + name)
    }

    @Test("A change lists arrivals and departures by name, sorted")
    func change() {
        let change = SourceListChange.between(
            [source("A (1)"), source("B (1)")], [source("C (1)"), source("A (1)"), source("B (0)")])
        #expect(change.arrived.map(\.name) == ["B (0)", "C (1)"])
        #expect(change.departed.map(\.name) == ["B (1)"])
        #expect(!change.isEmpty)
    }

    @Test("The same list in another order is no change")
    func reorderedList() {
        let change = SourceListChange.between([source("A (1)"), source("B (1)")], [source("B (1)"), source("A (1)")])
        #expect(change.isEmpty)
    }

    @Test("A source listed twice arrives once")
    func duplicateNames() {
        let change = SourceListChange.between([], [source("A (1)"), source("A (1)")])
        #expect(change.arrived.map(\.name) == ["A (1)"])
    }

    @Test("A source whose computer was renamed leaves and a new one arrives")
    func renamedComputer() {
        let change = SourceListChange.between([source("STUDIO-MAC.LOCAL (Cam)")], [source("MAC (Cam)")])
        #expect(change.departed.map(\.inputID.rawValue) == ["ndi:STUDIO-MAC.LOCAL (Cam)"])
        #expect(change.arrived.map(\.inputID.rawValue) == ["ndi:MAC (Cam)"])
    }

    @Test("The first round returns what NDI listed, and later changes arrive in order")
    func firstRoundThenChanges() async throws {
        let discovery = SourceDiscovery(firstRoundTimeout: 1, waitTimeout: 1) {
            ScriptedFinder(script: [
                (true, [source("A (1)")]),
                (true, [source("A (1)"), source("B (1)")]),
                (true, [source("A (1)"), source("B (1)")]),
                (true, [source("B (1)")]),
            ])
        }
        let started = try #require(await discovery.start())
        #expect(started.initial.map(\.name) == ["A (1)"])
        var changes: [SourceListChange] = []
        for await change in started.changes {
            changes.append(change)
            if changes.count == 2 { break }
        }
        discovery.stop()
        #expect(changes[0] == SourceListChange(arrived: [source("B (1)")], departed: []))
        #expect(changes[1] == SourceListChange(arrived: [], departed: [source("A (1)")]))
    }

    @Test("A first round with nothing found returns an empty list")
    func emptyFirstRound() async throws {
        let discovery = SourceDiscovery(firstRoundTimeout: 1, waitTimeout: 1) {
            ScriptedFinder(script: [(false, [])])
        }
        let started = try #require(await discovery.start())
        discovery.stop()
        #expect(started.initial.isEmpty)
    }

    @Test("Discovery returns nil when NDI cannot make a finder")
    func noFinder() async {
        let discovery = SourceDiscovery { nil }
        #expect(await discovery.start() == nil)
    }

    @Test("Stopping discovery finishes the change stream")
    func stopFinishes() async throws {
        let discovery = SourceDiscovery(firstRoundTimeout: 1, waitTimeout: 1) { ScriptedFinder(script: []) }
        let started = try #require(await discovery.start())
        discovery.stop()
        var count = 0
        for await _ in started.changes { count += 1 }
        #expect(count == 0)
    }

    @Test("Bonjour's PolicyDenied reads as a refused Local Network permission")
    func policyDenied() {
        #expect(LocalNetworkMonitor.isPolicyDenied(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))))
        #expect(!LocalNetworkMonitor.isPolicyDenied(.dns(DNSServiceErrorType(kDNSServiceErr_NoSuchName))))
        #expect(!LocalNetworkMonitor.isPolicyDenied(.posix(.ECONNREFUSED)))
    }

    @Test("The refusal's message names the setting and reopening Tingra")
    func refusalMessage() {
        let message = LocalNetworkMonitor.refusalMessage
        #expect(message.contains("System Settings > Privacy & Security > Local Network"))
        #expect(message.contains("quit and reopen Tingra"))
        #expect(message.contains("tingra-cli serve"))
    }
}
