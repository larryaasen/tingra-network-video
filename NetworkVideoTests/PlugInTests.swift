//
//  PlugInTests.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Foundation
import Testing
import TingraEventBus
import TingraPlugInKit

/// Activation, registration, and the contract with Tingra's front ends.
@Suite("Plug-in")
struct PlugInTests {
    @Test("The plug-in's id matches its Info.plist, and its name carries no NDI mark")
    func identity() {
        let plugIn = NetworkVideoPlugIn()
        #expect(plugIn.id.rawValue == "com.moonwink.tingra.networkvideo")
        #expect(!plugIn.name.contains("NDI"))
        #expect(NetworkVideoPlugIn.eventDomain.rawValue == plugIn.id.rawValue)
    }

    @Test("The plug-in carries NDI's trademark notice once, with a link to NDI's site")
    func attribution() throws {
        let plugIn = NetworkVideoPlugIn()
        #expect(plugIn.attributions.count == 1)
        let attribution = try #require(plugIn.attributions.first)
        #expect(attribution.text == "NDI® is a registered trademark of Vizrt NDI AB.")
        #expect(attribution.url == URL(string: "https://ndi.video"))
        #expect(attribution.url != nil)
    }

    @Test("The notice reaches Tingra through the kit's protocol, not only the class")
    func attributionThroughTheProtocol() {
        let plugIn: any PlugIn = NetworkVideoPlugIn()
        #expect(plugIn.attributions.map(\.text) == ["NDI® is a registered trademark of Vizrt NDI AB."])
    }

    @Test("Without NDI's runtime, nothing is registered and the error names the fix")
    func missingRuntime() async throws {
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let inputs = RecordingInputRegistry()
        let plugIn = NetworkVideoPlugIn(
            loadRuntime: { throw NDIRuntimeError.notInstalled(searched: ["/usr/local/lib/libndi.dylib"]) },
            makeDiscovery: { _ in SourceDiscovery { nil } })
        try await plugIn.activate(in: makeContext(inputs: inputs, eventBus: bus))
        let events = await recorder.finish()
        #expect(inputs.inputs.isEmpty)
        let missing = try #require(events.first { $0.name == "runtime.missing" })
        #expect(missing.group == .error)
        #expect(missing.domain == NetworkVideoPlugIn.eventDomain)
        #expect(missing.params?["reason"] == .string("notInstalled"))
        #expect(missing.params?["url"] == .string("https://ndi.video"))
    }

    @Test("When NDI cannot make a finder, nothing is registered and an error is reported")
    func noFinder() async throws {
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let inputs = RecordingInputRegistry()
        let plugIn = NetworkVideoPlugIn(loadRuntime: { emptyRuntime }, makeDiscovery: { _ in SourceDiscovery { nil } })
        try await plugIn.activate(in: makeContext(inputs: inputs, eventBus: bus))
        let events = await recorder.finish()
        #expect(inputs.inputs.isEmpty)
        #expect(events.contains { $0.name == "runtime.loaded" })
        #expect(events.contains { $0.name == "finder.unavailable" && $0.group == .error })
    }

    @Test("Sources found at activation are registered as network inputs before it returns")
    func initialSources() async throws {
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let inputs = RecordingInputRegistry()
        let discovery = SourceDiscovery(firstRoundTimeout: 1, waitTimeout: 1) {
            ScriptedFinder(script: [(true, [source("STUDIO (Camera 2)"), source("STUDIO (Slides)")])])
        }
        let plugIn = NetworkVideoPlugIn(loadRuntime: { emptyRuntime }, makeDiscovery: { _ in discovery })
        try await plugIn.activate(in: makeContext(inputs: inputs, eventBus: bus))
        discovery.stop()
        let registered = inputs.inputs
        #expect(registered.map(\.id.rawValue) == ["ndi:STUDIO (Camera 2)", "ndi:STUDIO (Slides)"])
        #expect(registered.map(\.name) == ["Camera 2 (STUDIO)", "Slides (STUDIO)"])
        #expect(registered.allSatisfy { $0.kind == .network && $0.media == [.video, .audio] })
        let events = await recorder.finish()
        #expect(events.filter { $0.name == "input.discovered" }.count == 2)
        #expect(!events.contains { $0.name == "device.connected" })
    }

    @Test("Arrivals and departures register, unregister, and report device events with kind, id, and name")
    func changes() async throws {
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let inputs = RecordingInputRegistry()
        let registrar = SourceRegistrar(
            inputs: inputs, eventBus: bus,
            makeInput: { NetworkInput(source: $0, runtime: emptyRuntime, clock: TestClock(), eventBus: bus) })
        await registrar.discovered(source("A (1)"))
        await registrar.apply(SourceListChange(arrived: [source("B (1)")], departed: [source("A (1)")]))
        let events = await recorder.finish()
        #expect(inputs.inputs.map(\.id.rawValue) == ["ndi:B (1)"])
        #expect(inputs.unregistered == [InputID(rawValue: "ndi:A (1)")])
        let disconnected = try #require(events.first { $0.name == "device.disconnected" })
        #expect(disconnected.group == .event)
        #expect(disconnected.params?["kind"] == .string("network"))
        #expect(disconnected.params?["id"] == .string("ndi:A (1)"))
        #expect(disconnected.params?["name"] == .string("1 (A)"))
        let connected = try #require(events.first { $0.name == "device.connected" })
        #expect(connected.params?["id"] == .string("ndi:B (1)"))
        let order = events.map(\.name).filter { $0.hasPrefix("device.") }
        #expect(order == ["device.disconnected", "device.connected"])
    }

    @Test("An input the registry refuses is traced and not announced")
    func refusedRegistration() async throws {
        let bus = EventBus()
        let recorder = EventRecorder(bus: bus)
        let inputs = RecordingInputRegistry()
        let registrar = SourceRegistrar(
            inputs: inputs, eventBus: bus,
            makeInput: { NetworkInput(source: $0, runtime: emptyRuntime, clock: TestClock(), eventBus: bus) })
        await registrar.apply(SourceListChange(arrived: [source("A (1)")], departed: []))
        await registrar.apply(SourceListChange(arrived: [source("A (1)")], departed: []))
        let events = await recorder.finish()
        #expect(events.filter { $0.name == "device.connected" }.count == 1)
        #expect(events.contains { $0.name == "input.register.skipped" && $0.group == .trace })
    }

    @Test("A network input declares one toggle, off by default, for full-scale senders")
    func inputParameters() async {
        let input = NetworkInput(
            source: source("A (1)"), runtime: emptyRuntime, clock: TestClock(), eventBus: EventBus())
        #expect(input.parameters.count == 1)
        let toggle = NetworkInput.fullScaleAudioParameter
        #expect(toggle.kind == .toggle)
        #expect(toggle.key == "fullScaleAudio")
        #expect(toggle.isOn(in: [:]) == false)
        #expect(toggle.isOn(in: ["fullScaleAudio": .bool(true)]) == true)
    }

    @Test("Stopping an input that never started is safe, and finishes its streams")
    func stopWithoutStart() async {
        let input = NetworkInput(
            source: source("A (1)"), runtime: emptyRuntime, clock: TestClock(), eventBus: EventBus())
        let frames = input.frames()
        let audio = input.audio()
        await input.stop()
        await input.stop()
        var frameCount = 0
        for await _ in frames { frameCount += 1 }
        var audioCount = 0
        for await _ in audio { audioCount += 1 }
        #expect(frameCount == 0 && audioCount == 0)
    }

    @Test("A second frames consumer finishes the first")
    func secondConsumer() async {
        let input = NetworkInput(
            source: source("A (1)"), runtime: emptyRuntime, clock: TestClock(), eventBus: EventBus())
        let first = input.frames()
        _ = input.frames()
        var count = 0
        for await _ in first { count += 1 }
        #expect(count == 0)
    }

    @Test("Starting an input whose runtime cannot make a receiver throws, naming the source")
    func startWithoutReceiver() async {
        let input = NetworkInput(
            source: source("STUDIO (Cam)"), runtime: emptyRuntime, clock: TestClock(), eventBus: EventBus())
        await #expect(throws: ReceiveError.receiverUnavailable(source: "Cam (STUDIO)")) {
            try await input.start()
        }
        await input.stop()
    }
}
