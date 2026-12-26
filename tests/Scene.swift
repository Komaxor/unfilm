// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

// A simulated clip with known corners.
import Foundation
import Dispatch

let W = 1280, H = 720, frames = 48
let unit = [Pt(x: 0, y: 0), Pt(x: 1, y: 0), Pt(x: 1, y: 1), Pt(x: 0, y: 1)]
var failures = 0
func check(_ ok: Bool, _ text: String) {
    print(ok ? "  ok    \(text)" : "  FAIL  \(text)")
    if !ok { failures += 1 }
}
func px(_ v: Double) -> String { String(format: "%.2f px", v) }

/// A 16:10 screen seen by a hand held camera: slow sway plus tremor.
func trueCorners(_ t: Int) -> Quad {
    let s = Double(t) / 30, f = 1070.0
    let ax = -0.24 + 0.012 * sin(1.7 * s) + 0.003 * sin(19 * s), ay = 0.28 + 0.014 * cos(1.3 * s) + 0.003 * sin(23 * s), az = 0.03 + 0.008 * sin(2.3 * s)
    let mx = 0.02 + 0.018 * sin(2.1 * s) + 0.003 * sin(17 * s), my = 0.012 * cos(1.9 * s) + 0.003 * sin(21 * s + 1), mz = 1.32 + 0.02 * sin(1.1 * s)
    return Quad(p: unit.map { c in
        var x = c.x - 0.5, y = (c.y - 0.5) / 1.6, z = 0.0
        (x, y) = (x * cos(az) - y * sin(az), x * sin(az) + y * cos(az))
        (x, z) = (x * cos(ay) + z * sin(ay), z * cos(ay) - x * sin(ay))
        (y, z) = (y * cos(ax) - z * sin(ax), y * sin(ax) + z * cos(ax))
        return Pt(x: 639.5 + f * (x + mx) / (z + mz), y: 359.5 + f * (y + my) / (z + mz))
    })
}

/// The side that a dark window touches, or nil for a bright page. Order: top, right, bottom, left.
var darkSide: Int?

/// Brightness in screen coordinates: moving content, a black bezel, a grey wall.
func scene(_ u: Double, _ v: Double, _ t: Int) -> Double {
    if let s = darkSide { return darkScene(u, v, s) }
    if u < -0.03 || u > 1.03 || v < -0.05 || v > 1.07 { return 96 + 14 * sin(u * 5) * cos(v * 4) }
    if u < 0 || u > 1 || v < 0 || v > 1 { return 14 }
    if v < 0.05 { return 205 }
    if u < 0.18 { return Int(v * 24) % 2 == 0 && u > 0.03 && u < 0.14 ? 120 : 226 }
    let row = v * 16 + Double(t) * 0.05, long = 0.35 + 0.5 * abs(sin(row.rounded(.down) * 7.3))
    if row - row.rounded(.down) < 0.4 && u > 0.22 && u < 0.22 + long * 0.7 { return 70 }
    return 242
}

/// A wallpaper with a window that is as dark as the frame, in front of a brighter wall and table.
/// The wallpaper reaches side `s` only near the two corners. A lit scroll bar runs beside that side.
func darkScene(_ u: Double, _ v: Double, _ s: Int) -> Double {
    if u < -0.03 || u > 1.03 || v < -0.05 || v > 1.05 { return v < 0.6 ? 165 : 105 }
    if u < 0 || u > 1 || v < 0 || v > 1 { return 40 }
    let (deep, along) = [(v, u), (1 - u, v), (1 - v, u), (u, v)][s]
    if deep < 0.6 && along > 0.05 && along < 0.88 {
        let bar = s % 2 == 0 ? deep / 1.6 : deep   // equally far from the border on all sides
        if bar > 0.008 && bar < 0.016 && along > 0.5 && along < 0.8 { return 170 }
        let text = deep > 0.15 && deep < 0.5 && along > 0.15 && along < 0.8 && Int(v * 40) % 4 == 0
        return text ? 170 : 42
    }
    return 185 + 15 * sin(u * 9 + v * 4)
}

func film(_ t: Int, _ out: UnsafeMutablePointer<UInt8>) {
    guard let h = Homography.fit(trueCorners(t).p, unit) else { return }
    DispatchQueue.concurrentPerform(iterations: H) { y in
        var seed = UInt64(t * 7919 + y * 104729 + 1)
        for x in 0..<W {
            var light = 0.0
            for a in 0..<3 { for b in 0..<3 {
                let p = h.apply(Pt(x: Double(x) + Double(a - 1) / 3, y: Double(y) + Double(b - 1) / 3))
                light += pow(scene(p.x, p.y, t) / 255, 2.2)
            } }
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            let v = pow(light / 9, 1 / 2.2) * 255 + Double(seed % 7) - 3
            let o = out + (y * W + x) * 4, g = UInt8(max(0, min(255, v)))
            o[0] = g; o[1] = g; o[2] = g; o[3] = 255
        }
    }
}

/// Largest corner error of a clip that is followed and measured with `detect`.
func worstCorner(_ clip: [UnsafeMutablePointer<UInt8>], detect: @escaping (Gray) -> Found?) -> Double {
    let (gw, gh) = Gray.analysisSize(W, H), sx = Double(W) / Double(gw), sy = Double(H) / Double(gh)
    let tracker = ScreenTracker(detect: detect)
    for p in clip { tracker.add(Gray.fromBGRA(p, W, H, W * 4)) }
    guard let coarse = tracker.finish() else { return .infinity }
    let refiner = EdgeRefiner(guess: coarse.map { $0.scaled(sx, sy) }, w: W, h: H)
    for p in clip { refiner.add(Frame(p: UnsafePointer(p), w: W, h: H, stride: W * 4)) }
    return zip(refiner.finish().quads, clip.indices).map { $0.maxDistance(trueCorners($1)) }.max()!
}

let sideNames = ["top", "right", "bottom", "left"]

func finish() -> Never {
    print(failures == 0 ? "All passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
