//
//  OwnSources.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

import Synchronization

/// The NDI sources this process sends, so discovery leaves them out of this
/// Tingra's inputs.
///
/// A shot that showed the program's own output would feed the program back into
/// itself. Only this process's sources are hidden: one sent by another app on
/// this Mac, or by `tingra-cli`, still appears.
final class OwnSources: Sendable {
    /// The full names, by whether they are still sent.
    private let names = Mutex<Names>(Names())

    /// What ``names`` holds.
    private struct Names {
        /// Names being sent under now.
        var sending: Set<String> = []
        /// Names no longer sent under that NDI's list may still hold; NDI
        /// drops a source about a second after its sender is freed.
        var leaving: Set<String> = []
    }

    /// Makes a sender and records its full name before any list can be read
    /// for it: ``visible(in:)`` waits until the name is recorded, so a source
    /// NDI lists the moment it exists is never taken for another's.
    ///
    /// - Parameter make: Makes the sender.
    /// - Returns: What `make` returned.
    func recording(_ make: () -> (any ProgramSender)?) -> (any ProgramSender)? {
        var sender: (any ProgramSender)?
        names.withLock { names in
            sender = make()
            guard let name = sender?.sourceName else { return }
            names.sending.insert(name)
            names.leaving.remove(name)
        }
        return sender
    }

    /// Records that a sender was freed. Its name stays hidden until NDI's list
    /// no longer has it.
    ///
    /// - Parameter name: The sender's full name.
    func ended(_ name: String) {
        names.withLock { names in
            guard names.sending.remove(name) != nil else { return }
            names.leaving.insert(name)
        }
    }

    /// The sources in NDI's list that this process does not send.
    ///
    /// - Parameter current: NDI's list as just read.
    /// - Returns: The list without this process's own sources.
    func visible(in current: [NetworkSource]) -> [NetworkSource] {
        names.withLock { names in
            names.leaving.formIntersection(current.map(\.name))
            return current.filter { !names.sending.contains($0.name) && !names.leaving.contains($0.name) }
        }
    }
}
