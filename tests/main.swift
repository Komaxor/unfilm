// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

let detect: (Gray) -> Found? = { bestScreen($0, brightCandidates($0)) }
let frame = UnsafeMutablePointer<UInt8>.allocate(capacity: W * H * 4)
let (gw, gh) = Gray.analysisSize(W, H)
let sx = Double(W) / Double(gw), sy = Double(H) / Double(gh)

print("Detection in a single frame")
film(0, frame)
let found = detect(Gray.fromBGRA(frame, W, H, W * 4))
check(found != nil, "a screen is found")
if let f = found { let e = f.quad.scaled(sx, sy).maxDistance(trueCorners(0)); check(e < 5, "corners within 5 px (\(px(e)))") }
for i in 0..<(W * H * 4) { frame[i] = 90 }
check(detect(Gray.fromBGRA(frame, W, H, W * 4)) == nil, "nothing is found in an empty picture")

print("A dark window that touches one side")
for side in 0..<4 {
    darkSide = side
    film(0, frame)
    let g = Gray.fromBGRA(frame, W, H, W * 4)
    var outline = unit   // this side lies on the outer edge of the frame
    let (a, b) = (side, (side + 1) % 4)
    switch side {
    case 0: outline[a].y = -0.05; outline[b].y = -0.05
    case 1: outline[a].x = 1.03; outline[b].x = 1.03
    case 2: outline[a].y = 1.05; outline[b].y = 1.05
    default: outline[a].x = -0.03; outline[b].x = -0.03
    }
    let start = Quad(p: outline.map(Homography.fit(unit, trueCorners(0).p)!.apply)).scaled(1 / sx, 1 / sy)
    let e = bestScreen(g, [start])?.quad.scaled(sx, sy).maxDistance(trueCorners(0)) ?? .infinity
    check(e < 5, "\(sideNames[side]): the screen is found inside the frame (\(px(e)))")
}
darkSide = nil

print("Tracking and measuring a clip")
let clip = UnsafeMutablePointer<UInt8>.allocate(capacity: W * H * 4 * frames)
for t in 0..<frames { film(t, clip + t * W * H * 4) }
let tracker = ScreenTracker(detect: detect)
for t in 0..<frames { tracker.add(Gray.fromBGRA(clip + t * W * H * 4, W, H, W * 4)) }
check(tracker.trackedFrames == frames, "all \(frames) frames are followed")
guard let coarse = tracker.finish() else { print("no track"); exit(1) }
let refiner = EdgeRefiner(guess: coarse.map { $0.scaled(sx, sy) }, w: W, h: H)
for t in 0..<frames { refiner.add(Frame(p: UnsafePointer(clip + t * W * H * 4), w: W, h: H, stride: W * 4)) }
let result = refiner.finish()
let errors = (0..<frames).map { t in result.quads[t].maxDistance(trueCorners(t)) }
let mean = errors.reduce(0, +) / Double(frames), worst = errors.max()!
check(mean < 1, "average of the worst corner below 1 px (\(px(mean)))")
check(worst < 2, "never more than 2 px off (\(px(worst)))")

print("Corners placed by hand")
var placed = result.quads[0]
placed.p[0].x -= 9; placed.p[2].x += 1
let kept = honour(placed, result.quads, tol: 2.5)
check(dist(kept[0].p[0], placed.p[0]) < 1e-6, "a clear correction is used exactly")
check(dist(kept[0].p[2], result.quads[0].p[2]) < 1e-6, "a tiny one keeps the measured corner")
check(dist(kept[frames - 1].p[0], result.quads[frames - 1].p[0]) > 5, "the correction carries through the clip")

print("Straightened picture")
let OW = 640, OH = 400
let flat = UnsafeMutablePointer<UInt8>.allocate(capacity: OW * OH * 4)
warp(clip, W, H, W * 4, quad: result.quads[0], bend: result.bend, trim: result.trim, flat, OW, OH, OW * 4)
var off = 0.0, n = 0.0
for y in stride(from: 4, to: OH - 4, by: 7) { for x in stride(from: 4, to: OW - 4, by: 7) {
    off += abs(Double(flat[(y * OW + x) * 4]) - scene((Double(x) + 0.5) / Double(OW), (Double(y) + 0.5) / Double(OH), 0)); n += 1
} }
check(off / n < 8, String(format: "matches the original screen (average difference %.1f of 255)", off / n))
let edge = (0..<OW).filter { flat[(OW + $0) * 4] < 60 }.count
check(edge == 0, "no black frame left along the top")

finish()
