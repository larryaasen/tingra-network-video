//
//  NetworkOutputProvider.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Foundation
import TingraEventBus
import TingraPlugInKit

/// The NDI output: the program sent as an NDI source for each destination on
/// the `ndi` scheme (PLUGINS.md, Decision 62).
///
/// The destination's URL names the source, `ndi:Tingra%20Program`, and NDI puts
/// the computer's name in front: `STUDIO-MAC (Tingra Program)`. There is no
/// server and no stream key.
struct NetworkOutputProvider: StreamingServiceProvider {
    /// The URL scheme served.
    static let scheme = "ndi"

    /// The provider's stable id.
    let id = OutputID(rawValue: "ndi")

    /// The operator-facing name, which says what the output is compatible with.
    let name = "NDI Output"

    /// The URL schemes served.
    let schemes = [NetworkOutputProvider.scheme]

    /// The one template offered when an operator adds a destination. It has no
    /// stream key page, since there is no stream key.
    var destinationTemplates: [DestinationTemplate] {
        guard let url = URL(string: "ndi:Tingra%20Program") else { return [] }
        return [DestinationTemplate(id: "ndi", name: "NDI", url: url)]
    }

    /// The names this process sends under, hidden from its own source list.
    private let ownSources: OwnSources

    /// The clock the delivered frame rate is measured on.
    private let clock: any EngineClock

    /// The host's event bus.
    private let eventBus: EventBus

    /// Makes NDI's sender for a source name and frame rate, on the thread that
    /// will use it.
    private let makeSender: SenderSession.MakeSender

    /// Creates the provider.
    ///
    /// - Parameters:
    ///   - ownSources: Where the names sent under are recorded.
    ///   - clock: The master clock.
    ///   - eventBus: The host's event bus.
    ///   - makeSender: Makes NDI's sender.
    init(
        ownSources: OwnSources, clock: any EngineClock, eventBus: EventBus,
        makeSender: @escaping SenderSession.MakeSender
    ) {
        self.ownSources = ownSources
        self.clock = clock
        self.eventBus = eventBus
        self.makeSender = makeSender
    }

    /// Makes the service for one destination of one stream.
    ///
    /// - Parameter configuration: The session's settings, read for the frame
    ///   rate; NDI does the compression its own way.
    /// - Returns: The service, which has not started.
    func makeStreamingService(configuration: StreamConfiguration) -> any StreamingService {
        NetworkOutputService(
            configuration: SenderSession.Configuration(
                frameRate: configuration.frameRate, ownSources: ownSources, clock: clock, eventBus: eventBus,
                makeSender: makeSender))
    }

    /// The source name a destination's URL gives: everything after the scheme,
    /// percent-decoded.
    ///
    /// A name NDI would show as blank is refused, since NDI would send under
    /// the app's own file name instead. NDI turns the characters it reserves
    /// into spaces, so a name of nothing else is blank too.
    ///
    /// - Parameter url: The destination's URL.
    /// - Returns: The name receivers see after the computer's.
    /// - Throws: `StreamingServiceError.unsupportedDestination`, naming the fix.
    static func sourceName(from url: URL) throws(StreamingServiceError) -> String {
        let text = url.absoluteString
        let encoded = text.firstIndex(of: ":").map { String(text[text.index(after: $0)...]) } ?? ""
        let name = encoded.removingPercentEncoding ?? encoded
        let shown = name.unicodeScalars.filter {
            !reservedCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }
        guard !shown.isEmpty, !name.unicodeScalars.contains("\0") else {
            throw .unsupportedDestination(
                "The NDI® destination has no source name. Put the name receivers should see after ndi: in the "
                    + "destination's URL, such as ndi:Tingra%20Program.")
        }
        return name
    }

    /// The characters NDI does not allow in a source name and shows as spaces
    /// (https://docs.ndi.video/all/developing-with-ndi/sdk/ndi-send).
    private static let reservedCharacters = CharacterSet(charactersIn: "\\/:*?\"<>|")
}
