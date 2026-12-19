//
//  LocalNetworkMonitor.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Foundation
import Network
import Synchronization
import dnssd

/// Learns whether macOS refused Tingra access to the local network, which NDI's
/// finder cannot say: refused, it lists nothing, the same as a network with no
/// sources (PLUGINS.md, Decision 70).
///
/// A Bonjour browse for NDI's service type moves to `waiting` with
/// `PolicyDenied` when access is refused, at once on a launch where it already
/// is and the moment the operator answers Don't Allow on the first. That state
/// is reported once. Nothing tries to recover while running: a finder made while
/// refused stays blind once access is turned on, so the fix ends with reopening
/// Tingra.
final class LocalNetworkMonitor: Sendable {
    /// NDI's Bonjour service type, from NDI's public documentation.
    static let serviceType = "_ndi._tcp"

    /// The browse whose state carries the refusal.
    private let browser: NWBrowser

    /// The queue the Network framework delivers the browse's states on; its API
    /// takes no other kind of executor.
    private let queue = DispatchQueue(label: "com.moonwink.tingra.networkvideo.local-network")

    /// Whether the refusal has been reported, so it is reported once.
    private let reported = Atomic<Bool>(false)

    /// Creates the monitor. Nothing is browsed until ``start()``.
    ///
    /// - Parameter onRefused: Called once, when the browse reports a refusal.
    init(onRefused: @escaping @Sendable () -> Void) {
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self] state in
            guard case .waiting(let error) = state, Self.isPolicyDenied(error) else { return }
            guard let self, !self.reported.exchange(true, ordering: .relaxed) else { return }
            onRefused()
        }
    }

    /// Starts the browse, for the life of the process.
    func start() {
        browser.start(queue: queue)
    }

    /// Whether a browse error is macOS refusing local network access.
    ///
    /// - Parameter error: The error a `waiting` or `failed` state carries.
    /// - Returns: True for Bonjour's `PolicyDenied`.
    static func isPolicyDenied(_ error: NWError) -> Bool {
        guard case .dns(let code) = error else { return false }
        return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied)
    }

    /// The operator-facing message for a refusal: the cause, then the whole fix.
    static let refusalMessage =
        "macOS is not letting Tingra reach the local network, so no NDI® sources can be found. "
        + "Turn Tingra on in System Settings > Privacy & Security > Local Network, then quit and reopen Tingra "
        + "(or restart tingra-cli serve)."
}
