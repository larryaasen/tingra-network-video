//
//  SourceDiscovery.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import CNDI
import Foundation
import Synchronization

/// What discovery needs from NDI's finder: a wait for the list to change, and
/// the list itself. A seam, so the discovery thread is tested without NDI.
///
/// A finder lives on the discovery thread that made it and never leaves it, so
/// it need not be `Sendable`.
protocol SourceFinder {
    /// Blocks until NDI's list of sources changes or the timeout passes.
    ///
    /// - Parameter timeoutMilliseconds: The longest to wait.
    /// - Returns: Whether NDI says the list changed.
    func waitForChange(timeoutMilliseconds: UInt32) -> Bool

    /// The sources NDI knows of right now.
    func currentSources() -> [NetworkSource]
}

/// NDI's finder, made and destroyed on the discovery thread.
final class NDIFinder: SourceFinder {
    /// NDI's function table.
    private let api: NDIlib_v6

    /// NDI's finder instance.
    private let instance: NDIlib_find_instance_t

    /// Makes a finder that lists sources on this Mac too, with NDI's groups and
    /// discovery settings left to NDI's own config file (Decision 64).
    ///
    /// - Parameter api: NDI's function table.
    /// - Returns: Nil if NDI cannot make a finder.
    init?(api: NDIlib_v6) {
        guard let create = api.find_create_v2 else { return nil }
        var settings = NDIlib_find_create_t(show_local_sources: true, p_groups: nil, p_extra_ips: nil)
        guard let instance = create(&settings) else { return nil }
        self.api = api
        self.instance = instance
    }

    /// Frees NDI's finder.
    deinit {
        api.find_destroy?(instance)
    }

    /// Waits in NDI's change call (Decision 60).
    func waitForChange(timeoutMilliseconds: UInt32) -> Bool {
        api.find_wait_for_sources?(instance, timeoutMilliseconds) ?? false
    }

    /// Copies NDI's current list; NDI owns the array, which stays valid only
    /// until the next call on this finder.
    func currentSources() -> [NetworkSource] {
        var count: UInt32 = 0
        guard let sources = api.find_get_current_sources?(instance, &count), count > 0 else { return [] }
        return (0..<Int(count)).compactMap { index in
            let source = sources[index]
            guard let name = source.p_ndi_name.map({ String(cString: $0) }), !name.isEmpty else { return nil }
            return NetworkSource(name: name, urlAddress: source.p_url_address.map { String(cString: $0) })
        }
    }
}

/// Finds NDI sources with one finder on one thread for the life of the
/// process, blocked in NDI's change call, never a timer (PLUGINS.md,
/// Decision 60).
///
/// ``start()`` waits for NDI's first answer, at most ``firstRoundTimeout``, so a
/// one-shot command run right after activation lists the sources already on the
/// network. Every later change arrives on the returned stream.
final class SourceDiscovery: Sendable {
    /// The first round's bound, in milliseconds (Decision 60, spike row 7).
    static let firstRoundMilliseconds: UInt32 = 1000

    /// The wait after the first round, in milliseconds. A return at the timeout
    /// does nothing; it only lets the thread see a stop request.
    static let waitMilliseconds: UInt32 = 5000

    /// Makes the finder, on the discovery thread.
    private let makeFinder: @Sendable () -> (any SourceFinder)?

    /// The sources this process sends, left out of every list.
    private let ownSources: OwnSources

    /// The first round's bound.
    private let firstRoundTimeout: UInt32

    /// Each later wait's timeout.
    private let waitTimeout: UInt32

    /// Set to end the thread after its current wait. Production never sets it;
    /// a bundle's discovery runs as long as the process does.
    private let stopRequested = Atomic<Bool>(false)

    /// Creates discovery over a finder factory.
    ///
    /// - Parameters:
    ///   - ownSources: The sources this process sends, which are never listed.
    ///   - firstRoundTimeout: The first round's bound, in milliseconds.
    ///   - waitTimeout: Each later wait's timeout, in milliseconds.
    ///   - makeFinder: Makes the finder; called once, on the discovery thread.
    init(
        ownSources: OwnSources = OwnSources(),
        firstRoundTimeout: UInt32 = SourceDiscovery.firstRoundMilliseconds,
        waitTimeout: UInt32 = SourceDiscovery.waitMilliseconds,
        makeFinder: @escaping @Sendable () -> (any SourceFinder)?
    ) {
        self.ownSources = ownSources
        self.firstRoundTimeout = firstRoundTimeout
        self.waitTimeout = waitTimeout
        self.makeFinder = makeFinder
    }

    /// The first round's sources and the stream of every later change.
    struct Started: Sendable {
        /// The sources NDI listed in its first round.
        let initial: [NetworkSource]
        /// Each later change, in order. Finishes only when discovery stops.
        let changes: AsyncStream<SourceListChange>
    }

    /// Starts the discovery thread and waits for its first round.
    ///
    /// - Returns: The first round and the later changes, or nil when NDI could
    ///   not make a finder.
    func start() async -> Started? {
        let (changes, continuation) = AsyncStream.makeStream(
            of: SourceListChange.self, bufferingPolicy: .unbounded)
        return await withCheckedContinuation { (first: CheckedContinuation<Started?, Never>) in
            let thread = Thread { [self] in
                run(first: first, changes: changes, continuation: continuation)
            }
            thread.name = "com.moonwink.tingra.networkvideo.discovery"
            thread.start()
        }
    }

    /// Asks the thread to end after its current wait, finishing the changes.
    func stop() {
        stopRequested.store(true, ordering: .relaxed)
    }

    /// The discovery thread's body: the first round, then a wait per change.
    ///
    /// - Parameters:
    ///   - first: Resumed once, with the first round.
    ///   - changes: The stream handed back with the first round.
    ///   - continuation: Where later changes are yielded.
    private func run(
        first: CheckedContinuation<Started?, Never>,
        changes: AsyncStream<SourceListChange>,
        continuation: AsyncStream<SourceListChange>.Continuation
    ) {
        guard let finder = makeFinder() else {
            continuation.finish()
            first.resume(returning: nil)
            return
        }
        _ = finder.waitForChange(timeoutMilliseconds: firstRoundTimeout)
        var known = SourceListChange.between([], ownSources.visible(in: finder.currentSources())).arrived
        first.resume(returning: Started(initial: known, changes: changes))
        while !stopRequested.load(ordering: .relaxed) {
            guard finder.waitForChange(timeoutMilliseconds: waitTimeout) else { continue }
            let current = ownSources.visible(in: finder.currentSources())
            let change = SourceListChange.between(known, current)
            known = SourceListChange.between([], current).arrived
            if !change.isEmpty {
                continuation.yield(change)
            }
        }
        continuation.finish()
    }
}
