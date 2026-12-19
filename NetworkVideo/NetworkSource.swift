//
//  NetworkSource.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import TingraPlugInKit

/// One NDI source on the network, as NDI's finder lists it.
///
/// A source is known by its full NDI name, `MACHINE (Source)`, which NDI keeps
/// unique on a network. A source whose computer changes its name comes back as
/// a different source, and so a different input; nothing matches the two
/// (PLUGINS.md, Decision 69).
struct NetworkSource: Hashable, Sendable {
    /// The prefix of every input id the plug-in registers (Decision 59).
    static let inputIDPrefix = "ndi:"

    /// The source's full NDI name, e.g. `STUDIO-MAC (Camera 2)`.
    let name: String

    /// The name Tingra shows: the source's own name first, then its computer's,
    /// e.g. `Camera 2 (STUDIO-MAC)`. Lists cut a long name at its end, so this
    /// order keeps the part that tells one computer's sources apart. Only
    /// shown: the id and everything handed to NDI keep NDI's own order.
    ///
    /// A name not in NDI's form, or with either part empty, is shown as it is.
    var displayName: String {
        guard name.hasSuffix(")"), let opening = name.firstRange(of: " (") else { return name }
        let computer = name[..<opening.lowerBound]
        let ownName = name[opening.upperBound...].dropLast()
        guard !computer.isEmpty, !ownName.isEmpty else { return name }
        return "\(ownName) (\(computer))"
    }

    /// NDI's address for the source, handed back to NDI when connecting so it
    /// need not look the source up again. Opaque, and never shown.
    let urlAddress: String?

    /// The id of the input registered for this source: `ndi:` and the full name.
    var inputID: InputID {
        InputID(rawValue: Self.inputIDPrefix + name)
    }
}

/// What changed between two of the finder's lists: the sources that arrived
/// and the ones that left, each sorted by name.
struct SourceListChange: Equatable, Sendable {
    /// Sources in the new list and not the old.
    let arrived: [NetworkSource]

    /// Sources in the old list and not the new.
    let departed: [NetworkSource]

    /// Whether nothing arrived or left. NDI can say its list changed when it
    /// did not (spike findings, row 4), so a change is always computed, never
    /// trusted.
    var isEmpty: Bool {
        arrived.isEmpty && departed.isEmpty
    }

    /// Compares two lists by source name.
    ///
    /// - Parameters:
    ///   - old: The list last seen.
    ///   - new: The list just read.
    /// - Returns: The arrivals and departures.
    static func between(_ old: [NetworkSource], _ new: [NetworkSource]) -> SourceListChange {
        let oldNames = Set(old.map(\.name))
        let newNames = Set(new.map(\.name))
        return SourceListChange(
            arrived: unique(new.filter { !oldNames.contains($0.name) }),
            departed: unique(old.filter { !newNames.contains($0.name) })
        )
    }

    /// The sources with each name kept once, sorted by name.
    ///
    /// - Parameter sources: Sources that may repeat a name.
    /// - Returns: One source per name, in name order.
    private static func unique(_ sources: [NetworkSource]) -> [NetworkSource] {
        var seen = Set<String>()
        return sources.filter { seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
    }
}
