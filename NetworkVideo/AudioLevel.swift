//
//  AudioLevel.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-19.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

/// How NDI's sample level relates to Tingra's, in both directions (PLUGINS.md,
/// Decisions 61 and 62).
enum AudioLevel {
    /// The NDI sample value of a full-scale Tingra sample. NDI puts a sample of
    /// 1.0 at its reference level with 20 dB of headroom above it, where Tingra
    /// puts full scale at 1.0, so a received sample is divided by this and a
    /// sent one multiplied by it (the SMPTE row of
    /// https://docs.ndi.video/all/developing-with-ndi/sdk/frame-types).
    static let fullScaleInNDI: Float = 10
}
