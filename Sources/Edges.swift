// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

// No Apple frameworks, so that the tests also run on Linux.
import Foundation
import Dispatch

/// Outward bow of each side at its middle, as a share of the screen size. Lenses and video stabilisation bend long edges,
/// by the same amount throughout a clip.
struct Bend {
    var e = [0.0, 0.0, 0.0, 0.0]
    @inline(__always) func apply(_ u: Double, _ v: Double) -> Pt {
        let a = 4 * v * (1 - v), b = 4 * u * (1 - u)
        return Pt(x: u + a * (e[1] * u - e[3] * (1 - u)), y: v + b * (e[2] * v - e[0] * (1 - v)))
    }
}

/// Samples in linear light, so that blur stays symmetric around the true edge.
struct Frame {
    let p: UnsafePointer<UInt8>, w: Int, h: Int, stride: Int
    static let light: [Float] = (0..<256).map { let x = pow(Double($0) / 255, 2.2); return Float(x / (2 - x)) }
    func contains(_ q: Pt, _ m: Double) -> Bool {
        q.x >= m && q.y >= m && q.x <= Double(w) - 1 - m && q.y <= Double(h) - 1 - m
    }
    @inline(__always) func at(_ x: Double, _ y: Double, _ t: UnsafePointer<Float>) -> Float {
        let cx = min(max(x, 0), Double(w) - 1.001), cy = min(max(y, 0), Double(h) - 1.001)
        let ix = Int(cx), iy = Int(cy), fx = Float(cx - Double(ix)), fy = Float(cy - Double(iy))
        @inline(__always) func v(_ q: UnsafePointer<UInt8>) -> Float { t[(Int(q[0]) * 77 + Int(q[1]) * 102 + Int(q[2]) * 77) >> 8] }
        let a = p + iy * stride + ix * 4, b = a + stride
        let r = v(a) + (v(a + 4) - v(a)) * fx, s = v(b) + (v(b + 4) - v(b)) * fx
        return r + (s - r) * fy
    }
}

struct EdgeSet {
    var side = [[SIMD3<Float>]](repeating: [], count: 4)
    var other = [[[SIMD3<Float>]]](repeating: [], count: 4)   // competing lines close to the border
    var blur: Float = 0      // half width of the blur in pixels
}

enum Edges {
    /// `u` is the pixel unit (1 at 1920 px), `R` the search distance in units.
    static func measure(_ f: Frame, _ q: Quad, u: Double, R: Int) -> EdgeSet {
        func all<T>(_ start: T, _ work: @escaping (Int) -> T) -> [T] {
            var r = [T](repeating: start, count: 4)
            r.withUnsafeMutableBufferPointer { b in
                let o = UnsafeMutableBufferPointer(rebasing: b[...])
                DispatchQueue.concurrentPerform(iterations: 4) { o[$0] = work($0) }
            }
            return r
        }
        let prof = all(Profiles()) { Profiles(f, q.p[$0], q.p[($0 + 1) % 4], u: u, R: R) }
        // A bezel is about equally dark on all sides. Where the surround is much brighter, it is hidden or out of the picture,
        // and the side must not lock onto lines in the content.
        let dark = prof.filter { $0.vis.count >= 16 }.map(\.ring).sorted()
        guard dark.count >= 2 else { return EdgeSet() }
        let usual = dark[(dark.count - 1) / 2]
        let none: ([SIMD3<Float>], [[SIMD3<Float>]], Float) = ([], [], 0), limit: Float = 4 * usual + 0.01
        let r = all(none) { i in side(prof[i], D: min(prof[i].ring, limit), u: u, R: R) }
        let b = r.map { $0.2 }.filter { $0 > 0 }.sorted()
        return EdgeSet(side: r.map { $0.0 }, other: r.map { $0.1 }, blur: b.isEmpty ? 0 : b[b.count / 2])
    }

    @inline(__always) private static func at(_ k: Int) -> Double { 0.004 + 0.992 * Double(k) / 127 }
    private struct Cand { var s: Float, w: Float, blur: Float, lit: Bool }

    private static let M = 128, pad = 18, eps: Float = 0.0006

    /// Brightness from inside to outside, at M positions along a side.
    private struct Profiles {
        var a = Pt(x: 0, y: 0), b = Pt(x: 0, y: 0), v: [Float] = [], vis: [Int] = []
        var ring: Float = 0   // bezel brightness: the darkest place on the way outward
        init() {}
        init(_ f: Frame, _ a: Pt, _ b: Pt, u: Double, R: Int) {
            self.a = a; self.b = b
            let n = 2 * (R + pad) + 1, dir = (b - a) * (1 / max(1, dist(a, b))), nrm = Pt(x: dir.y, y: -dir.x)
            v = [Float](repeating: 0, count: M * n)
            Frame.light.withUnsafeBufferPointer { t in
                for k in 0..<M {
                    let c = a + (b - a) * at(k)
                    guard f.contains(c, 1) else { continue }
                    vis.append(k)
                    for j in 0..<n {
                        let p = c + nrm * (Double(j - R - pad) * u)
                        var s: Float = 0
                        for o in -2...2 { s += f.at(p.x + dir.x * Double(o) * u, p.y + dir.y * Double(o) * u, t.baseAddress!) }
                        v[k * n + j] = s / 5
                    }
                }
            }
            var r = vis.map { k -> Float in
                var m = Float.infinity
                for j in (R + pad + 5)..<(n - 1) { m = min(m, (v[k * n + j - 1] + v[k * n + j] + v[k * n + j + 1]) / 3) }
                return m
            }
            r.sort()
            ring = r.isEmpty ? 0 : r[r.count / 3]
        }
    }

    /// Returns the border points, those of competing lines, and the blur. D is the bezel brightness.
    private static func side(_ pr: Profiles, D: Float, u: Double, R: Int) -> ([SIMD3<Float>], [[SIMD3<Float>]], Float) {
        let n = 2 * (R + pad) + 1, a = pr.a, b = pr.b, vis = pr.vis, prof = pr.v
        guard vis.count >= 16 else { return ([], [], 0) }
        let dir = (b - a) * (1 / max(1, dist(a, b))), nrm = Pt(x: dir.y, y: -dir.x)   // outward
        var cands = [[Cand]](repeating: [], count: M)
        prof.withUnsafeBufferPointer { all in
            for k in vis {
                let p = all.baseAddress! + k * n
                var l: [Cand] = []
                for j in pad..<(n - pad) {
                    // The border is where half of the brightness is lost.
                    // P: a little inside, F: darkest a little outside, G: brightest further inside.
                    // Glossy bezels mirror the picture in a dim strip. Its outer edge has G well above P and loses.
                    var P: Float = 0
                    for e in 5...11 { P += p[j - e] }
                    P /= 7
                    var F = Float.infinity, G = P
                    for e in 7...16 { F = min(F, (p[j + e - 1] + p[j + e] + p[j + e + 1]) / 3) }
                    for e in 8...16 { G = max(G, (p[j - e - 1] + p[j - e] + p[j - e + 1]) / 3) }
                    let half = (P + F) / 2
                    guard (p[j] - half) * (p[j + 1] - half) <= 0, p[j] != p[j + 1], (p[j] > p[j + 1]) == (P > F) else { continue }
                    let s = Float(j - R - pad) + (p[j] - half) / (p[j] - p[j + 1])
                    let m = log((F + eps) / (D + eps)) / 0.9
                    let strip = P / G
                    // capped, so that length wins over a few bright spots
                    var w = min(0.6, abs(P - F) / (P + F + eps)) * (P > F ? max(0.15, strip * strip.squareRoot()) : 0.5)
                    w *= exp(-m * m / 2) * exp(-s * s / Float(R * R))
                    let full = F + 0.85 * (P - F)
                    var e = j
                    while e > j - 10, (p[e] - full) * (P > F ? 1 : -1) < 0 { e -= 1 }
                    let blur = Float(j - e) + 0.5
                    w *= min(1, 5 / blur)
                    if w > 0.04 { l.append(Cand(s: s, w: w, blur: blur, lit: P > 3 * F + eps)) }
                }
                cands[k] = l.sorted { $0.w > $1.w }.prefix(4).map { $0 }
            }
        }
        // Line with the most support, then a parabola, because lenses bend long edges.
        // `tight` separates lines that are a few pixels apart.
        // `outermost` counts lit places beyond the line against it.
        let edge = cands.map { c in c.filter { $0.w > 0.1 }.max { $0.s < $1.s } }
        typealias Border = (votes: Float, pick: [(Int, Cand)], curve: (Float, Float, Float))
        func strongest(_ among: [Int], tight: Bool = false, outermost: Bool = false, lit: Bool = false) -> Border? {
            let cands = lit ? cands.map { $0.filter(\.lit) } : cands
            let edge = lit ? cands.map { c in c.max { $0.s < $1.s } } : edge
            func vote(_ s0: Float, _ s1: Float, _ tol: Float) -> Float {
                var v: Float = 0
                for k in among {
                    let e = s0 + (s1 - s0) * Float(k) / Float(M - 1)
                    var b: Float = 0
                    for c in cands[k] { b = max(b, c.w * (1 - abs(c.s - e) / tol)) }
                    v += b
                    if outermost, let o = edge[k], o.s - e > 1 { v -= 4 * o.w }
                }
                return v
            }
            var best: (Float, Float, Float) = (0, 0, 0)
            for s0 in stride(from: -R, through: R, by: 2) { for s1 in stride(from: -R, through: R, by: 2) {
                let v = vote(Float(s0), Float(s1), outermost ? 2.5 : 4)
                if v > best.0 { best = (v, Float(s0), Float(s1)) }
            } }
            let rough = best
            best.0 = 0
            for d0 in stride(from: Float(-2), through: 2, by: 0.5) { for d1 in stride(from: Float(-2), through: 2, by: 0.5) {
                let v = vote(rough.1 + d0, rough.2 + d1, outermost ? 1.5 : 3)
                if v > best.0 { best = (v, rough.1 + d0, rough.2 + d1) }
            } }
            guard best.0 > (lit ? 0.03 : 0.1) * Float(vis.count) else { return nil }
            var c0 = best.1, c1 = best.2 - best.1, c2: Float = 0
            var pick: [(Int, Cand)] = []
            for round in 0..<8 {
                let tol: Float = outermost ? 1.3 : round < 3 ? 3.5 : round < 6 || !tight ? 2 : 1.3
                pick = []
                for k in vis {
                    let t = Float(k) / Float(M - 1), e = c0 + c1 * t + c2 * t * (1 - t)
                    if let c = cands[k].min(by: { abs($0.s - e) < abs($1.s - e) }), abs(c.s - e) < tol { pick.append((k, c)) }
                }
                guard pick.count >= 12 else { return nil }
                let span = Float(pick.last!.0 - pick.first!.0) / Float(M - 1)
                var A = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 3)
                for (k, c) in pick {
                    let t = Float(k) / Float(M - 1)
                    let e = c0 + c1 * t + c2 * t * (1 - t), w = Double(c.w / (0.3 + abs(c.s - e)))
                    let r = [1, Double(t), Double(t * (1 - t)), Double(c.s)]
                    for y in 0..<3 { for x in 0..<4 { A[y][x] += w * r[y] * r[x] } }
                }
                A[2][2] += span > 0.7 ? 0.02 * A[0][0] : 1e6
                A[1][1] += 1e-6
                for c in 0..<3 { for r in 0..<3 where r != c {
                    let g = A[r][c] / A[c][c]
                    for x in c..<4 { A[r][x] -= g * A[c][x] }
                } }
                c0 = Float(A[0][3] / A[0][0]); c1 = Float(A[1][3] / A[1][1]); c2 = max(-24, min(24, Float(A[2][3] / A[2][2])))
            }
            return (best.0, pick, (c0, c1, c2))
        }
        func points(_ pick: [(Int, Cand)]) -> [SIMD3<Float>] {
            pick.map { k, c in
                let p = a + (b - a) * at(k) + nrm * (Double(c.s) * u)
                return SIMD3(Float(p.x), Float(p.y), c.w)
            }
        }
        // A mostly dark side shows its border only where something lit reaches it. Lines in the picture, such as a window edge
        // or a scroll bar, can be longer. Nothing lit lies beyond the border, so the outermost lit line is used unless it is
        // further inside.
        func litLine(_ long: Border?) -> Border? {
            if let l = long, l.pick.filter({ $0.1.lit }).count * 2 >= vis.count { return nil }
            guard let l = strongest(vis, outermost: true, lit: true) else { return nil }
            func middle(_ b: Border) -> Float { b.curve.0 + b.curve.1 / 2 + b.curve.2 / 6 }
            return long.map { middle($0) - middle(l) < 1 } ?? true ? l : nil
        }
        let long = strongest(vis)
        guard let first = litLine(long) ?? long else { return ([], [], 0) }
        let blurs = first.pick.map { $0.1.blur * Float(u) }.sorted()

        // Unexplained places may show the real border, for example beside a line of text.
        // The shape of the whole screen decides later.
        let close = Set(first.pick.filter { k, c in
            let t = Float(k) / Float(M - 1)
            return abs(c.s - first.curve.0 - first.curve.1 * t - first.curve.2 * t * (1 - t)) < 1.2
        }.map { $0.0 })
        let rest = vis.filter { !close.contains($0) }
        guard rest.count >= 12 else { return (points(first.pick), [], blurs[blurs.count / 2]) }
        var other: [[SIMD3<Float>]] = []
        if let l = strongest(rest, tight: true), l.votes > 0.25 * first.votes { other.append(points(l.pick)) }
        if let l = strongest(vis, tight: true, outermost: true), l.votes > 0.15 * first.votes { other.append(points(l.pick)) }
        if let l = strongest(vis, tight: true) { other.append(points(l.pick)) }
        return (points(first.pick), other, blurs[blurs.count / 2])
    }

    // MARK: Lines

    /// Offsets from the side a-b at a and at b, with covariance.
    struct Line { var s0: Double, s1: Double, v00: Double, v01: Double, v11: Double, rms: Double }

    static func line(_ pts: [Pt], _ w: [Double], _ a: Pt, _ b: Pt, bow: Double, u: Double) -> Line? {
        guard pts.count >= 12 else { return nil }
        let len = max(1, dist(a, b)), d = (b - a) * (1 / len), n = Pt(x: d.y, y: -d.x)
        let t = pts.map { (($0.x - a.x) * d.x + ($0.y - a.y) * d.y) / len }
        let s = pts.indices.map { (pts[$0].x - a.x) * n.x + (pts[$0].y - a.y) * n.y - 4 * bow * t[$0] * (1 - t[$0]) }
        var s0 = 0.0, s1 = 0.0, A = 0.0, B = 0.0, C = 0.0, rms = 1.0
        var r = [Double](repeating: 0, count: pts.count)
        for round in 0..<8 {
            A = 1e-9; B = 0; C = 1e-9
            var p = 0.0, q = 0.0
            for i in pts.indices {
                let k = w[i] * (round == 0 ? 1 : 1 / (1 + pow(r[i] / (0.5 * u), 2)))
                let e = 1 - t[i], g = t[i]
                A += k * e * e; B += k * e * g; C += k * g * g; p += k * e * s[i]; q += k * g * s[i]
            }
            let det = A * C - B * B
            guard det > 1e-9 else { return nil }
            s0 = (C * p - B * q) / det; s1 = (A * q - B * p) / det
            for i in pts.indices { r[i] = s[i] - s0 * (1 - t[i]) - s1 * t[i] }
        }
        let m = r.map { abs($0) }.sorted()
        rms = max(0.15 * u, 1.48 * m[m.count / 2])
        let det = A * C - B * B, v = rms * rms * 4   // neighbouring samples are not independent
        return Line(s0: s0, s1: s1, v00: v * C / det, v01: -v * B / det, v11: v * A / det, rms: rms)
    }

    static func meet(_ a: Pt, _ b: Pt, _ c: Pt, _ d: Pt) -> Pt? {
        let u = b - a, v = d - c, den = cross(u, v)
        return abs(den) < 1e-6 ? nil : a + u * (cross(c - a, v) / den)
    }
}

final class EdgeRefiner {
    private let guess: [Quad]
    private let w: Int, h: Int, u: Double
    private var sets: [EdgeSet] = []
    init(guess: [Quad], w: Int, h: Int) { self.guess = guess; self.w = w; self.h = h; u = max(0.5, Double(max(w, h)) / 1920) }

    func add(_ f: Frame) {
        let q = guess[min(sets.count, guess.count - 1)]
        var s = Edges.measure(f, q, u: u, R: 12)
        // the coarse track was off: measure again from here
        if let n = corners(s, q), n.isConvex, case let d = n.maxDistance(q), d > 4 * u, d < 30 * u {
            s = Edges.measure(f, n, u: u, R: 12)
        }
        let keep = min(4, guess.count / 6000 + 1)   // saves memory in long clips
        if keep > 1 {
            func thin(_ p: [SIMD3<Float>]) -> [SIMD3<Float>] { p.enumerated().filter { $0.offset % keep == 0 }.map { $0.element } }
            for i in 0..<4 { s.side[i] = thin(s.side[i]); s.other[i] = s.other[i].map(thin) }
        }
        sets.append(s)
    }
    /// Sides without points stay where they are.
    private func corners(_ e: EdgeSet, _ q: Quad) -> Quad? {
        var ends: [(Pt, Pt)] = []
        for s in 0..<4 {
            let a = q.p[s], b = q.p[(s + 1) % 4], d = (b - a) * (1 / max(1, dist(a, b))), n = Pt(x: d.y, y: -d.x)
            let l = Edges.line(points(e.side[s]), e.side[s].map { Double($0.z) }, a, b, bow: 0, u: u)
            ends.append(l.map { (a + n * $0.s0, b + n * $0.s1) } ?? (a, b))
        }
        var p: [Pt] = []
        for s in 0..<4 {
            let l = ends[(s + 3) % 4], m = ends[s]
            guard let x = Edges.meet(l.0, l.1, m.0, m.1) else { return nil }
            p.append(x)
        }
        return Quad(p: p)
    }

    struct Result { var quads: [Quad]; var bend: Bend; var trim: Double; var rms: Double; var model: RigidModel? }

    private func points(_ s: [SIMD3<Float>]) -> [Pt] { s.map { Pt(x: Double($0.x), y: Double($0.y)) } }
    private static func across(_ q: Quad, _ s: Int) -> Double {
        (dist(q.p[(s + 1) % 4], q.p[(s + 2) % 4]) + dist(q.p[(s + 3) % 4], q.p[s])) / 2
    }

    /// One bow per side for the whole clip, solved together with a free line in every frame.
    private func fitBend() -> Bend {
        var bend = Bend()
        for s in 0..<4 {
            var rows: [([Double], [Double], [Double], Double)] = []   // t, offset, weight, pixels per unit of bow
            for i in Swift.stride(from: 0, to: sets.count, by: max(1, sets.count / 300)) {
                let e = sets[i].side[s]
                guard e.count * min(4, guess.count / 6000 + 1) >= 60 else { continue }
                let q = guess[min(i, guess.count - 1)], a = q.p[s], b = q.p[(s + 1) % 4], len = max(1, dist(a, b))
                let d = (b - a) * (1 / len), p = points(e)
                let t = p.map { (($0.x - a.x) * d.x + ($0.y - a.y) * d.y) / len }
                guard t.max()! - t.min()! > 0.8 else { continue }
                rows.append((t, p.map { ($0.x - a.x) * d.y - ($0.y - a.y) * d.x }, e.map { Double($0.z) }, EdgeRefiner.across(q, s)))
            }
            guard rows.count >= min(20, max(5, sets.count / 3)) else { continue }
            var e = 0.0
            for round in 0..<12 {
                var num = 0.0, den = 1e-9
                for (t, o, w0, px) in rows {
                    var w = w0, r = o
                    for pass in 0..<2 {   // 0: weights, 1: normal equations
                        var A = 1e-9, B = 0.0, C = 1e-9, y0 = 0.0, y1 = 0.0, x0 = 0.0, x1 = 0.0
                        for i in t.indices {
                            let g = t[i], h = 1 - g, x = 4 * g * h * px, y = pass == 0 ? o[i] - e * x : o[i]
                            A += w[i] * h * h; B += w[i] * h * g; C += w[i] * g * g
                            y0 += w[i] * h * y; y1 += w[i] * g * y; x0 += w[i] * h * x; x1 += w[i] * g * x
                        }
                        let D = A * C - B * B
                        guard D > 1e-9 else { break }
                        let l0 = (C * y0 - B * y1) / D, l1 = (A * y1 - B * y0) / D, k0 = (C * x0 - B * x1) / D, k1 = (A * x1 - B * x0) / D
                        for i in t.indices {
                            let g = t[i], h = 1 - g, x = 4 * g * h * px
                            if pass == 0 {
                                r[i] = o[i] - e * x - l0 * h - l1 * g
                                w[i] = w0[i] / (1 + pow(r[i] / ((round < 4 ? 1.5 : 0.7) * u), 2))
                            } else {
                                let xr = x - k0 * h - k1 * g, yr = o[i] - l0 * h - l1 * g
                                num += w[i] * xr * yr; den += w[i] * xr * xr
                            }
                        }
                    }
                }
                e = num / den
            }
            bend.e[s] = max(-0.02, min(0.02, e))
        }
        return bend
    }

    /// Nil if the result is far from the coarse track.
    private func intersect(_ side: [[SIMD3<Float>]], _ start: Quad, _ bend: Bend) -> (Quad, [Edges.Line?])? {
        let pts = side.map { points($0) }
        var q = start, lines: [Edges.Line?] = []
        for _ in 0..<2 {
            var ends: [(Pt, Pt)] = []
            lines = []
            for s in 0..<4 {
                let a = q.p[s], b = q.p[(s + 1) % 4], d = (b - a) * (1 / max(1, dist(a, b))), n = Pt(x: d.y, y: -d.x)
                let m = Edges.line(pts[s], side[s].map { Double($0.z) }, a, b, bow: bend.e[s] * EdgeRefiner.across(q, s), u: u)
                lines.append(m); ends.append(m.map { (a + n * $0.s0, b + n * $0.s1) } ?? (a, b))
            }
            var c: [Pt] = []
            for s in 0..<4 { c.append(Edges.meet(ends[(s + 3) % 4].0, ends[(s + 3) % 4].1, ends[s].0, ends[s].1) ?? q.p[s]) }
            q = Quad(p: c)
            guard q.isConvex, q.maxDistance(start) < 40 * u else { return nil }
        }
        // offsets are now relative to the new corners
        for s in 0..<4 where lines[s] != nil { lines[s]!.s0 = 0; lines[s]!.s1 = 0 }
        return (q, lines)
    }

    func finish() -> Result {
        let bend = fitBend(), N = sets.count
        let start = (0..<N).map { i in guess[min(i, guess.count - 1)] }
        var lines = [[Edges.Line?]](repeating: [nil, nil, nil, nil], count: N)
        var ref = start
        func measureAll(_ work: @escaping (Int) -> (Quad, [Edges.Line?])?) {
            lines.withUnsafeMutableBufferPointer { lb in ref.withUnsafeMutableBufferPointer { rb in
                let L = UnsafeMutableBufferPointer(rebasing: lb[...]), Q = UnsafeMutableBufferPointer(rebasing: rb[...])
                DispatchQueue.concurrentPerform(iterations: N) { i in if let r = work(i) { Q[i] = r.0; L[i] = r.1 } }
            } }
        }
        measureAll { [self] i in intersect(sets[i].side, start[i], bend) }
        // of competing lines, take those that fit a rigid rectangle
        if let m = RigidModel.calibrate(ref, w: w, h: h, u: u) {
            let now = ref
            measureAll { [self] i in
                let s = sets[i]
                guard s.other.contains(where: { !$0.isEmpty }), let p = m.fit(now[i])?.0 else { return nil }
                let before = p.maxDistance(now[i])
                guard before > max(3 * m.misfit, 0.4 * u) else { return nil }
                var best: (Double, (Quad, [Edges.Line?])) = (0.5 * before, (now[i], [])), found = false
                var pick = [0, 0, 0, 0]
                while true {
                    var k = 0
                    while k < 4 { pick[k] += 1; if pick[k] <= s.other[k].count { break }; pick[k] = 0; k += 1 }
                    if k == 4 { break }
                    let side = (0..<4).map { pick[$0] == 0 ? s.side[$0] : s.other[$0][pick[$0] - 1] }
                    guard let r = intersect(side, start[i], bend), let q = m.fit(r.0)?.0 else { continue }
                    let e = q.maxDistance(r.0)
                    if e < best.0 { best = (e, r); found = true }
                }
                return found ? best.1 : nil
            }
        }
        let (quads, model) = Fusion.solve(ref: ref, weak: start, lines: lines, w: w, h: h, u: u)
        let rm = lines.flatMap { $0.compactMap { $0?.rms } }.sorted(), bl = sets.map { Double($0.blur) }.filter { $0 > 0 }.sorted()
        let size = quads.map { $0.area.squareRoot() }.sorted()
        let trim = bl.isEmpty ? 0.002 : min(0.006, max(0.002, bl[bl.count / 2] / size[size.count / 2]))
        return Result(quads: quads, bend: bend, trim: trim, rms: rm.isEmpty ? 0 : rm[rm.count / 2], model: model)
    }
}

/// Pinhole camera looking at a flat, rigid rectangle: eight corner coordinates, but only six degrees of freedom.
/// Exposes a side that is locked to the wrong edge.
struct RigidModel {
    var f: Double, aspect: Double, c: Pt, misfit = 0.0

    /// Best fitting pose, and the projector onto deviations that no pose explains.
    func fit(_ q: Quad) -> (Quad, [Double])? {
        let unit = [Pt(x: 0, y: 0), Pt(x: 1, y: 0), Pt(x: 1, y: 1), Pt(x: 0, y: 1)]
        let n = q.map { ($0 - c) * (1 / f) }
        guard let H = Homography.fit(unit, n.p) else { return nil }
        var h1 = SIMD3(H.m[0], H.m[3], H.m[6]), h2 = SIMD3(H.m[1], H.m[4], H.m[7]), h3 = SIMD3(H.m[2], H.m[5], H.m[8])
        func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a * b).sum() }
        func crs(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }
        let k = (h3.z < 0 ? -1.0 : 1.0) / dot(h1, h1).squareRoot()
        h1 *= k; h2 *= k; h3 *= k
        let hy = h2 - h1 * dot(h1, h2)
        guard dot(hy, hy) > 1e-12 else { return nil }
        // corners relative to the first, in camera axes
        let ey = hy / dot(hy, hy).squareRoot() / aspect
        var X = [SIMD3<Double>](arrayLiteral: SIMD3(repeating: 0), h1, h1 + ey, ey), t = h3
        let mid = (h1 + ey) / 2
        for i in 0..<4 { X[i] -= mid }
        t += mid
        var J = [Double](repeating: 0, count: 48), inv = [Double](), out = q
        for _ in 0..<8 {
            var r = [Double](repeating: 0, count: 8)
            for i in 0..<4 {
                let P = X[i] + t
                guard P.z > 1e-6 else { return nil }
                let g = f / P.z, x = P.x / P.z, y = P.y / P.z
                out.p[i] = Pt(x: c.x + f * x, y: c.y + f * y)
                r[2 * i] = q.p[i].x - out.p[i].x; r[2 * i + 1] = q.p[i].y - out.p[i].y
                // derivatives for a small rotation (w x X) and translation
                let axes = [SIMD3(0, -X[i].z, X[i].y), SIMD3(X[i].z, 0, -X[i].x), SIMD3(-X[i].y, X[i].x, 0),
                            SIMD3(1.0, 0, 0), SIMD3(0, 1.0, 0), SIMD3(0, 0, 1.0)]
                for (a, d) in axes.enumerated() {
                    J[(2 * i) * 6 + a] = g * (d.x - x * d.z); J[(2 * i + 1) * 6 + a] = g * (d.y - y * d.z)
                }
            }
            var A = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 6)
            for a in 0..<6 {
                for b in 0..<6 { for m in 0..<8 { A[a][b] += J[m * 6 + a] * J[m * 6 + b] } }
                for m in 0..<8 { A[a][12] += J[m * 6 + a] * r[m] }
                A[a][a] *= 1 + 1e-9; A[a][6 + a] = 1
            }
            for p in 0..<6 {
                var v = p
                for q in p..<6 where abs(A[q][p]) > abs(A[v][p]) { v = q }
                guard abs(A[v][p]) > 1e-12 else { return nil }
                A.swapAt(p, v)
                for q in 0..<6 where q != p { let e = A[q][p] / A[p][p]; for z in p..<13 { A[q][z] -= e * A[p][z] } }
            }
            var d = [Double](repeating: 0, count: 6)
            inv = [Double](repeating: 0, count: 36)
            for a in 0..<6 {
                let pivot: Double = A[a][a]
                d[a] = A[a][12] / pivot
                for b in 0..<6 { inv[a * 6 + b] = A[a][6 + b] / pivot }
            }
            let w = SIMD3(d[0], d[1], d[2]), th = dot(w, w).squareRoot()
            if th > 1e-12 {
                let e = w / th, co = cos(th), si = sin(th)
                for i in 0..<4 { X[i] = X[i] * co + crs(e, X[i]) * si + e * dot(e, X[i]) * (1 - co) }
            }
            t += SIMD3(d[3], d[4], d[5])
            if d.allSatisfy({ abs($0) < 1e-7 }) { break }
        }
        var N = [Double](repeating: 0, count: 64)
        for a in 0..<8 { for b in 0..<8 {
            var s = 0.0
            for i in 0..<6 { for j in 0..<6 { s += J[a * 6 + i] * inv[i * 6 + j] * J[b * 6 + j] } }
            N[a * 8 + b] = (a == b ? 1 : 0) - s
        } }
        return (out, N)
    }

    /// Focal length and proportions that explain the whole clip.
    static func calibrate(_ quads: [Quad], w: Int, h: Int, u: Double) -> RigidModel? {
        let c = Pt(x: Double(w - 1) / 2, y: Double(h - 1) / 2), size = Double(max(w, h))
        let use = Swift.stride(from: 0, to: quads.count, by: max(1, quads.count / 90)).map { quads[$0] }
        guard use.count >= 20 else { return nil }
        func eval(_ f: Double) -> RigidModel? {
            let v = use.compactMap { frameAspect($0, f: f, c: c) }.sorted()
            guard v.count * 2 > use.count else { return nil }
            var m = RigidModel(f: f, aspect: v[v.count / 2], c: c)
            var e: [Double] = []
            for q in use { if let (p, _) = m.fit(q) { for i in 0..<4 { e.append(dist(p.p[i], q.p[i])) } } else { e.append(1e3) } }
            e.sort()
            m.misfit = e[e.count / 2]
            return m
        }
        var best: RigidModel?
        for i in 0...20 { if let m = eval(size * 0.55 * pow(1.09, Double(i))), m.misfit < (best?.misfit ?? .infinity) { best = m } }
        var step = 1.045
        while step > 1.003, let b = best {
            for f in [b.f / step, b.f * step] { if let m = eval(f), m.misfit < best!.misfit { best = m } }
            step = step.squareRoot()
        }
        guard let b = best, b.misfit < 2 * u else { return nil }
        return b
    }
}

/// Least squares over the whole clip: edges weighted by certainty, tied together by smooth motion.
/// Hidden or dark sides are carried by the frames that show them.
enum Fusion {
    static func solve(ref: [Quad], weak: [Quad], lines: [[Edges.Line?]], w: Int, h: Int, u: Double) -> ([Quad], RigidModel?) {
        let N = ref.count
        guard N >= 5 else { return (ref, nil) }
        // hand shake (px per frame squared) that best predicts held out frames
        var best = (Double.infinity, 0.5)
        let m = min(N, 1200)
        for sa in [0.03, 0.06, 0.12, 0.25, 0.5, 1, 2, 4, 8, 16] {
            var e: [Double] = []
            let q = run(Array(ref[0..<m]), Array(weak[0..<m]), Array(lines[0..<m]), u: u, accel: sa * u, skip: 7, rounds: 8, model: nil, from: ref)
            for i in Swift.stride(from: 3, to: m, by: 7) { for s in 0..<4 where lines[i][s] != nil {
                let r = residual(q[i], ref[i], s)
                e.append(min(abs(r.0), 3 * u)); e.append(min(abs(r.1), 3 * u))
            } }
            if e.isEmpty { break }
            let c = e.reduce(0, +) / Double(e.count)
            if c < best.0 * 0.99 { best = (c, sa) }
        }
        var q = run(ref, weak, lines, u: u, accel: best.1 * u, skip: 0, rounds: 5, model: nil)
        var model = RigidModel.calibrate(q, w: w, h: h, u: u)
        for _ in 0..<2 {
            guard let m = model else { break }
            q = run(ref, weak, lines, u: u, accel: best.1 * u, skip: 0, rounds: 10, model: m, from: q)
            model = RigidModel.calibrate(q, w: w, h: h, u: u) ?? m
        }
        return (q, model)
    }
    private static func residual(_ q: Quad, _ m: Quad, _ s: Int) -> (Double, Double) {
        let a = m.p[s], b = m.p[(s + 1) % 4], d = (b - a) * (1 / max(1, dist(a, b))), n = Pt(x: d.y, y: -d.x)
        let x = q.p[s] - a, y = q.p[(s + 1) % 4] - b
        return (x.x * n.x + x.y * n.y, y.x * n.x + y.y * n.y)
    }
    private static func run(_ ref: [Quad], _ weak: [Quad], _ lines: [[Edges.Line?]], u: Double, accel: Double, skip: Int, rounds: Int,
                            model: RigidModel?, from: [Quad]? = nil) -> [Quad] {
        let N = ref.count, n = 8 * N, bw = 16
        var q = from ?? ref
        var A = [Double](repeating: 0, count: n * (bw + 1)), b = [Double](repeating: 0, count: n)
        for round in 0..<rounds {
            for i in A.indices { A[i] = 0 }
            for i in b.indices { b[i] = 0 }
            // lower band storage: A[r * (bw + 1) + (r - c)]
            func add(_ r: Int, _ c: Int, _ v: Double) { if r >= c { A[r * (bw + 1) + r - c] += v } }
            for i in 0..<N {
                let o = 8 * i
                for k in 0..<4 {   // coarse track, only matters where nothing better exists
                    let w = 1 / pow(12 * u, 2)
                    add(o + 2 * k, o + 2 * k, w); add(o + 2 * k + 1, o + 2 * k + 1, w)
                    b[o + 2 * k] += w * weak[i].p[k].x; b[o + 2 * k + 1] += w * weak[i].p[k].y
                }
                if let m = model, let (p, P) = m.fit(q[i]) {
                    // rolling shutter skews fast motion, so the rigid shape counts less there
                    let speed = (0..<4).reduce(0.0) { $0 + dist(q[min(i + 1, N - 1)].p[$1], q[max(i - 1, 0)].p[$1]) } / 8
                    let w = 1 / pow(max(0.3 * u, 1.5 * m.misfit) + 0.12 * speed, 2)
                    let z = p.p.flatMap { [$0.x, $0.y] }
                    for r in 0..<8 { for c in 0..<8 { add(o + r, o + c, w * P[r * 8 + c]); b[o + r] += w * P[r * 8 + c] * z[c] } }
                }
                if skip > 0, i % skip == 3 { continue }
                for s in 0..<4 {
                    guard let l = lines[i][s] else { continue }
                    let k0 = s, k1 = (s + 1) % 4, p0 = ref[i].p[k0], p1 = ref[i].p[k1]
                    let d = (p1 - p0) * (1 / max(1, dist(p0, p1))), nx = d.y, ny = -d.x
                    var f = 1.0
                    let fl = 0.12 * u * u, v00 = l.v00 + fl, v11 = l.v11 + fl, v01 = l.v01
                    let det = v00 * v11 - v01 * v01, i00 = v11 / det, i01 = -v01 / det, i11 = v00 / det
                    if round > 0 || from != nil {   // outliers lose influence
                        let r = residual(q[i], ref[i], s)
                        f = 1 / (1 + (r.0 * r.0 * i00 + 2 * r.0 * r.1 * i01 + r.1 * r.1 * i11) / 8)
                    }
                    let idx = [o + 2 * k0, o + 2 * k0 + 1, o + 2 * k1, o + 2 * k1 + 1]
                    let z0 = nx * p0.x + ny * p0.y, z1 = nx * p1.x + ny * p1.y
                    let J0 = [nx, ny, 0, 0], J1 = [0, 0, nx, ny]
                    for x in 0..<4 {
                        let g0 = f * (J0[x] * i00 + J1[x] * i01), g1 = f * (J0[x] * i01 + J1[x] * i11)
                        b[idx[x]] += g0 * z0 + g1 * z1
                        for y in 0..<4 { add(idx[x], idx[y], g0 * J0[y] + g1 * J1[y]) }
                    }
                }
            }
            let c = [1.0, -2, 1]
            for i in 1..<(N - 1) { for k in 0..<4 {
                let a = q[i - 1].p[k] - q[i].p[k] * 2 + q[i + 1].p[k]
                let f = round == 0 && from == nil ? 1 : 2 / (1 + (a.x * a.x + a.y * a.y) / (4 * accel * accel))   // allows sudden jerks
                let w = f / (accel * accel)
                for e in 0..<2 { for x in 0..<3 { for y in 0..<3 {
                    add(8 * (i - 1 + x) + 2 * k + e, 8 * (i - 1 + y) + 2 * k + e, w * c[x] * c[y])
                } } }
            } }
            cholesky(&A, &b, n, bw)
            for i in 0..<N { q[i] = Quad(p: (0..<4).map { Pt(x: b[8 * i + 2 * $0], y: b[8 * i + 2 * $0 + 1]) }) }
        }
        return q
    }
    private static func cholesky(_ A: inout [Double], _ b: inout [Double], _ n: Int, _ bw: Int) {
        let W = bw + 1
        A.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { x in
            for r in 0..<n {
                for c in max(0, r - bw)...r {
                    var s = a[r * W + r - c]
                    var k = max(0, r - bw, c - bw)
                    while k < c { s -= a[r * W + r - k] * a[c * W + c - k]; k += 1 }
                    a[r * W + r - c] = r == c ? max(s, 1e-12).squareRoot() : s / a[c * W]
                }
            }
            for r in 0..<n {
                var s = x[r]
                for c in max(0, r - bw)..<r { s -= a[r * W + r - c] * x[c] }
                x[r] = s / a[r * W]
            }
            for r in Swift.stride(from: n - 1, through: 0, by: -1) {
                var s = x[r]
                for c in (r + 1)..<max(r + 1, min(n, r + bw + 1)) { s -= a[c * W + c - r] * x[c] }
                x[r] = s / a[r * W]
            }
        } }
    }
}
