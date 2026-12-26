// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

// No Apple frameworks, so that the tests also run on Linux.
import Foundation
import Dispatch

struct Pt { var x: Double, y: Double }
func + (a: Pt, b: Pt) -> Pt { Pt(x: a.x + b.x, y: a.y + b.y) }
func - (a: Pt, b: Pt) -> Pt { Pt(x: a.x - b.x, y: a.y - b.y) }
func * (a: Pt, k: Double) -> Pt { Pt(x: a.x * k, y: a.y * k) }
func cross(_ a: Pt, _ b: Pt) -> Double { a.x * b.y - a.y * b.x }
func dist(_ a: Pt, _ b: Pt) -> Double { hypot(a.x - b.x, a.y - b.y) }

/// Top left, top right, bottom right, bottom left. y points down, integers are pixel centres.
struct Quad {
    var p: [Pt]
    var area: Double {
        var s = 0.0
        for i in 0..<4 { s += cross(p[i], p[(i + 1) % 4]) }
        return s / 2
    }
    var isConvex: Bool {
        for i in 0..<4 where cross(p[(i + 1) % 4] - p[i], p[(i + 2) % 4] - p[(i + 1) % 4]) <= 0 { return false }
        return true
    }
    func map(_ f: (Pt) -> Pt) -> Quad { Quad(p: p.map(f)) }
    func maxDistance(_ q: Quad) -> Double { (0..<4).map { dist(p[$0], q.p[$0]) }.max()! }
    func scaled(_ sx: Double, _ sy: Double) -> Quad {
        map { Pt(x: ($0.x + 0.5) * sx - 0.5, y: ($0.y + 0.5) * sy - 0.5) }
    }
    static func ordered(_ q: [Pt]) -> Quad {
        let c = (q[0] + q[1] + q[2] + q[3]) * 0.25
        let s = q.sorted { atan2($0.y - c.y, $0.x - c.x) < atan2($1.y - c.y, $1.x - c.x) }
        var k = 0
        for i in 1..<4 where s[i].x + s[i].y < s[k].x + s[k].y { k = i }
        return Quad(p: (0..<4).map { s[(k + $0) % 4] })
    }
}

final class Gray {
    let w: Int, h: Int
    let d: UnsafeMutablePointer<Float>
    init(w: Int, h: Int) {
        self.w = w; self.h = h
        d = .allocate(capacity: w * h)
        d.initialize(repeating: 0, count: w * h)
    }
    deinit { d.deallocate() }

    static func analysisSize(_ sw: Int, _ sh: Int) -> (Int, Int) {
        let k = min(1, 960.0 / Double(max(sw, sh)))
        return (max(16, Int((Double(sw) * k).rounded())), max(16, Int((Double(sh) * k).rounded())))
    }
    static func fromBGRA(_ src: UnsafePointer<UInt8>, _ sw: Int, _ sh: Int, _ stride: Int) -> Gray {
        let (w, h) = analysisSize(sw, sh)
        let g = Gray(w: w, h: h)
        DispatchQueue.concurrentPerform(iterations: h) { y in
            let y0 = y * sh / h, y1 = max(y0 + 1, (y + 1) * sh / h)
            for x in 0..<w {
                let x0 = x * sw / w, x1 = max(x0 + 1, (x + 1) * sw / w)
                var s = 0
                for yy in y0..<y1 {
                    var p = src + yy * stride + x0 * 4
                    for _ in x0..<x1 { s += Int(p[0]) * 29 + Int(p[1]) * 150 + Int(p[2]) * 77; p += 4 }
                }
                g.d[y * w + x] = Float(s) / Float(256 * (y1 - y0) * (x1 - x0))
            }
        }
        return g
    }
    func half() -> Gray {
        let g = Gray(w: w / 2, h: h / 2)
        for y in 0..<g.h {
            let a = d + 2 * y * w, b = a + w
            for x in 0..<g.w { g.d[y * g.w + x] = (a[2 * x] + a[2 * x + 1] + b[2 * x] + b[2 * x + 1]) * 0.25 }
        }
        return g
    }
    @inline(__always) func at(_ x: Float, _ y: Float) -> Float {
        let cx = min(max(x, 0), Float(w) - 1.001), cy = min(max(y, 0), Float(h) - 1.001)
        let ix = Int(cx), iy = Int(cy)
        let fx = cx - Float(ix), fy = cy - Float(iy)
        let p = d + iy * w + ix
        let a = p[0] + (p[1] - p[0]) * fx, b = p[w] + (p[w + 1] - p[w]) * fx
        return a + (b - a) * fy
    }
    func contains(_ p: Pt, _ m: Double) -> Bool {
        p.x >= m && p.y >= m && p.x <= Double(w) - 1 - m && p.y <= Double(h) - 1 - m
    }
}

// MARK: Homography

struct Homography {
    var m: [Double]   // row major
    @inline(__always) func apply(_ p: Pt) -> Pt {
        let z = m[6] * p.x + m[7] * p.y + m[8]
        return Pt(x: (m[0] * p.x + m[1] * p.y + m[2]) / z, y: (m[3] * p.x + m[4] * p.y + m[5]) / z)
    }
    static func mul(_ a: [Double], _ b: [Double]) -> [Double] {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { r[i * 3 + j] += a[i * 3 + k] * b[k * 3 + j] } } }
        return r
    }
    static func fit(_ a: [Pt], _ b: [Pt]) -> Homography? {
        guard a.count >= 4, a.count == b.count else { return nil }
        func norm(_ q: [Pt]) -> (Pt, Double) {
            var c = Pt(x: 0, y: 0)
            for p in q { c = c + p }
            c = c * (1 / Double(q.count))
            var s = 0.0
            for p in q { s += dist(p, c) }
            return (c, s < 1e-9 ? 1 : 1.4142 * Double(q.count) / s)
        }
        let (ca, sa) = norm(a), (cb, sb) = norm(b)
        var M = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<a.count {
            let p = (a[i] - ca) * sa, q = (b[i] - cb) * sb
            let r1 = [p.x, p.y, 1, 0, 0, 0, -q.x * p.x, -q.x * p.y, q.x]
            let r2 = [0, 0, 0, p.x, p.y, 1, -q.y * p.x, -q.y * p.y, q.y]
            for r in 0..<8 { for c in 0..<9 { M[r][c] += r1[r] * r1[c] + r2[r] * r2[c] } }
        }
        for c in 0..<8 {
            var pv = c
            for r in c..<8 where abs(M[r][c]) > abs(M[pv][c]) { pv = r }
            if abs(M[pv][c]) < 1e-12 { return nil }
            M.swapAt(c, pv)
            for r in 0..<8 where r != c {
                let f = M[r][c] / M[c][c]
                if f != 0 { for k in c..<9 { M[r][k] -= f * M[c][k] } }
            }
        }
        let v = (0..<8).map { M[$0][8] / M[$0][$0] } + [1]
        let ta = [sa, 0, -sa * ca.x, 0, sa, -sa * ca.y, 0, 0, 1]
        let ib = [1 / sb, 0, cb.x, 0, 1 / sb, cb.y, 0, 0, 1]
        let m = mul(mul(ib, v), ta)
        return m.allSatisfy { $0.isFinite } ? Homography(m: m) : nil
    }
    static func ransac(_ a: [Pt], _ b: [Pt], tol: Double) -> Homography? {
        let n = a.count
        guard n >= 8 else { return nil }
        var seed: UInt64 = 88172645463325252
        func rnd() -> Int { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Int(seed % UInt64(n)) }
        var best: [Int] = []
        for _ in 0..<150 {
            let k = [rnd(), rnd(), rnd(), rnd()]
            if Set(k).count < 4 { continue }
            guard let h = fit(k.map { a[$0] }, k.map { b[$0] }) else { continue }
            let inl = (0..<n).filter { dist(h.apply(a[$0]), b[$0]) < tol }
            if inl.count > best.count { best = inl }
            if best.count * 10 > n * 9 { break }
        }
        return best.count >= 8 ? fit(best.map { a[$0] }, best.map { b[$0] }) : nil
    }
}

// MARK: Optical flow

final class Pyramid {
    let l: [Gray]
    init(_ g: Gray) { let a = g.half(), b = a.half(); l = [g, a, b, b.half()] }
}

func features(_ g: Gray, in q: Quad) -> [Pt] {
    let c = (q.p[0] + q.p[1] + q.p[2] + q.p[3]) * 0.25
    let e = q.map { c + ($0 - c) * 1.1 }
    let x0 = max(12, Int(e.p.map(\.x).min()!)), x1 = min(g.w - 13, Int(e.p.map(\.x).max()!))
    let y0 = max(12, Int(e.p.map(\.y).min()!)), y1 = min(g.h - 13, Int(e.p.map(\.y).max()!))
    guard x1 > x0 + 20, y1 > y0 + 20 else { return [] }
    let cell = max(16, Int((Double((x1 - x0) * (y1 - y0)) / 320).squareRoot()))
    var out: [Pt] = []
    var cy = y0
    while cy < y1 {
        var cx = x0
        while cx < x1 {
            var best: Float = 60, bp: Pt?
            var y = cy
            while y < min(cy + cell, y1) {
                var x = cx
                while x < min(cx + cell, x1) {
                    var a: Float = 0, b: Float = 0, c2: Float = 0
                    for v in stride(from: -4, through: 4, by: 2) {
                        let r = g.d + (y + v) * g.w + x
                        for u in stride(from: -4, through: 4, by: 2) {
                            let gx = r[u + 1] - r[u - 1], gy = r[u + g.w] - r[u - g.w]
                            a += gx * gx; b += gx * gy; c2 += gy * gy
                        }
                    }
                    let l = (a + c2 - ((a - c2) * (a - c2) + 4 * b * b).squareRoot()) / 2
                    if l > best {
                        let p = Pt(x: Double(x), y: Double(y))
                        if (0..<4).allSatisfy({ cross(e.p[($0 + 1) % 4] - e.p[$0], p - e.p[$0]) > 0 }) { best = l; bp = p }
                    }
                    x += 3
                }
                y += 3
            }
            if let p = bp { out.append(p) }
            cx += cell
        }
        cy += cell
    }
    return out
}

func lucasKanade(_ A: Pyramid, _ B: Pyramid, _ p: Pt) -> Pt? {
    let r = 7, n = 15
    var gx: Float = 0, gy: Float = 0
    return withUnsafeTemporaryAllocation(of: Float.self, capacity: 3 * n * n) { t -> Pt? in
        for lv in stride(from: 3, through: 0, by: -1) {
            let a = A.l[lv], b = B.l[lv], s = Float(1 << lv)
            let px = (Float(p.x) + 0.5) / s - 0.5, py = (Float(p.y) + 0.5) / s - 0.5
            var h11: Float = 0, h12: Float = 0, h22: Float = 0
            var i = 0
            for v in -r...r { for u in -r...r {
                let x = px + Float(u), y = py + Float(v)
                let ix = (a.at(x + 1, y) - a.at(x - 1, y)) / 2, iy = (a.at(x, y + 1) - a.at(x, y - 1)) / 2
                t[i] = a.at(x, y); t[i + 1] = ix; t[i + 2] = iy; i += 3
                h11 += ix * ix; h12 += ix * iy; h22 += iy * iy
            } }
            let det = h11 * h22 - h12 * h12
            if det > 1 {
                for _ in 0..<12 {
                    var e1: Float = 0, e2: Float = 0
                    i = 0
                    for v in -r...r { for u in -r...r {
                        let df = t[i] - b.at(px + gx + Float(u), py + gy + Float(v))
                        e1 += df * t[i + 1]; e2 += df * t[i + 2]; i += 3
                    } }
                    let dx = (h22 * e1 - h12 * e2) / det, dy = (h11 * e2 - h12 * e1) / det
                    gx += dx; gy += dy
                    if dx * dx + dy * dy < 0.0004 { break }
                }
            } else if lv == 0 { return nil }
            if lv > 0 { gx *= 2; gy *= 2 }
        }
        let q = Pt(x: p.x + Double(gx), y: p.y + Double(gy))
        return B.l[0].contains(q, 3) ? q : nil
    }
}

// MARK: Edge snapping

struct Snap { var quad: Quad; var sides: Int; var score: Double; var found = [true, true, true, true], visible = 4
    /// Three sides, or all that are inside the picture.
    var isScreen: Bool { sides >= 3 || (sides == 2 && visible == 2) }
}

/// Moves each side onto the strongest edge within `R` pixels. Bright inside and dark outside wins, which avoids the outer bezel edge.
/// `ref`: edges whose surround differs from this bezel are ignored, and on a mostly dark side the outermost line is enough for
/// a small correction, even if it is short. `follow`: a hidden side moves along with the opposite one.
func snap(_ g: Gray, _ q: Quad, R: Double, ref: Bezel? = nil, follow: Bool = false) -> Snap {
    var lines: [(Pt, Pt)] = [], moved = [(Double, Double)?](repeating: nil, count: 4)
    var sides = 0, score = 0.0, seen = 0
    let N = Bezel.N, K = Int(R * 2)
    for i in 0..<4 {
        let known = ref?.levels(i)
        let a = q.p[i], b = q.p[(i + 1) % 4]
        let len = max(1, dist(a, b)), dir = (b - a) * (1 / len)
        let nrm = Pt(x: dir.y, y: -dir.x)   // outward
        var ts: [Double] = [], ss: [Double] = [], gs: [Double] = []
        var visible = 0
        for k in 0..<N {
            let t = 0.03 + 0.94 * Double(k) / Double(N - 1)
            let c = a + (b - a) * t
            guard g.contains(c, 2), g.contains(c + nrm * 3, 0) else { continue }
            visible += 1
            func I(_ s: Double) -> Double {
                let p = c + nrm * s
                var v: Float = 0
                for o in -1...1 { v += g.at(Float(p.x + dir.x * Double(o)), Float(p.y + dir.y * Double(o))) }
                return Double(v) / 3
            }
            let prof = (-K - 2...K + 6).map { I(Double($0) / 2) }
            var w = [Double](repeating: 0, count: 2 * K + 1)
            for j in 0...(2 * K) {
                let df = prof[j + 4] - prof[j], s = Double(j - K) / 2
                w[j] = min(abs(df), 40) * (df < 0 ? 1 : 0.5) * exp(-s * s / (0.5 * R * R))
                if let m = known?[k] { w[j] *= Bezel.match(prof[j + 8], m) }
            }
            var m = 0
            for j in 1...(2 * K) where w[j] > w[m] { m = j }
            guard w[m] > 4, m > 0, m < 2 * K else { continue }
            func G(_ j: Int) -> Double { abs(prof[j + 4] - prof[j]) }
            for _ in 0..<4 {
                if m > 1, G(m - 1) > G(m) { m -= 1 } else if m < 2 * K - 1, G(m + 1) > G(m) { m += 1 } else { break }
            }
            let den = G(m - 1) - 2 * G(m) + G(m + 1)
            let off = den < -1e-9 ? max(-1, min(1, 0.5 * (G(m - 1) - G(m + 1)) / den)) : 0
            ts.append(t); ss.append((Double(m - K) + off) / 2); gs.append(min(w[m], 60))
        }
        if visible > N / 4 { seen += 1 }
        var inl: [Int] = [], outer: [Int] = []
        if ts.count >= (ref == nil ? 10 : 5) {
            for u in stride(from: 0, to: ts.count / 2, by: 1) { for z in stride(from: ts.count - 1, to: ts.count / 2, by: ts.count < 20 ? -1 : -3) {
                let k = (ss[z] - ss[u]) / (ts[z] - ts[u]), c = ss[u] - k * ts[u]
                func distance(_ j: Int) -> Double { ss[j] - c - k * ts[j] }
                let r = ts.indices.filter { abs(distance($0)) < 1 }
                if r.count > inl.count { inl = r }
                if ref != nil, r.count > outer.count, !ts.indices.contains(where: { distance($0) >= 1 }) { outer = r }
            } }
        }
        let clear = inl.count >= 10 && Double(inl.count) > 0.4 * Double(visible)
        if !clear { inl = outer }
        if visible > N / 4, clear || inl.count >= 5 {
            var sw = 0.0, st = 0.0, sy = 0.0, stt = 0.0, sty = 0.0, sg = 0.0
            for j in inl { let w = gs[j]; sw += w; st += w * ts[j]; sy += w * ss[j]; stt += w * ts[j] * ts[j]; sty += w * ts[j] * ss[j]; sg += gs[j] }
            // a short stretch fixes only the offset, not the angle
            let short = clear ? visible < N * 2 / 5 : ts[inl.last!] - ts[inl.first!] < 0.4
            let k = short ? 0 : (sw * sty - st * sy) / max(1e-9, sw * stt - st * st)
            let c = (sy - k * st) / sw
            if !clear, max(abs(c), abs(c + k)) > 3 { lines.append((a, b)); continue }
            lines.append((a + nrm * c, b + nrm * (c + k)))
            moved[i] = (c, c + k)
            if !clear { continue }
            sides += 1
            score += Double(inl.count) / Double(visible) * (0.3 + 0.7 * sg / Double(inl.count) / 60)
        } else { lines.append((a, b)) }
    }
    if follow {
        for i in 0..<4 where moved[i] == nil {
            guard let m = moved[(i + 2) % 4] else { continue }
            let (a, b) = lines[i], d = (b - a) * (1 / max(1, dist(a, b))), n = Pt(x: d.y, y: -d.x)
            lines[i] = (a - n * m.1, b - n * m.0)
        }
    }
    var out: [Pt] = []
    for i in 0..<4 {
        let (a, b) = lines[(i + 3) % 4], (c, d) = lines[i]
        let u = b - a, v = d - c, den = cross(u, v)
        out.append(abs(den) < 1e-6 ? q.p[i] : a + u * (cross(c - a, v) / den))
    }
    let r = Quad(p: out)
    return r.isConvex ? Snap(quad: r, sides: sides, score: score / 4, found: moved.map { $0 != nil }, visible: seen) : Snap(quad: q, sides: 0, score: 0)
}

/// Brightness 3 px outside each side.
struct Bezel {
    static let N = 64
    static func match(_ x: Double, _ m: Double) -> Double {
        let s = 6 + 0.08 * m
        return exp(-(x - m) * (x - m) / (2 * s * s))
    }
    var v = [[Double?]](repeating: [Double?](repeating: nil, count: N), count: 4)
    /// Places seen for the first time must look like the rest.
    mutating func learn(_ g: Gray, _ q: Quad, rate: Double, sides: [Bool] = [true, true, true, true]) {
        let typical = rate < 1 ? median(v.flatMap { $0.compactMap { $0 } }) : nil
        for i in 0..<4 where sides[i] {
            let a = q.p[i], b = q.p[(i + 1) % 4], dir = (b - a) * (1 / max(1, dist(a, b)))
            for k in 0..<Bezel.N {
                let c = a + (b - a) * (0.03 + 0.94 * Double(k) / Double(Bezel.N - 1)) + Pt(x: dir.y, y: -dir.x) * 3
                guard g.contains(c, 1) else { continue }
                let x = Double(g.at(Float(c.x), Float(c.y)))
                if let o = v[i][k] { v[i][k] = o + (x - o) * rate }
                else if typical == nil || Bezel.match(x, typical!) > 0.1 { v[i][k] = x }
            }
        }
    }
    mutating func learnAround(_ g: Gray, _ q: Quad) {
        for i in 0..<4 {
            let a = q.p[i], b = q.p[(i + 1) % 4], dir = (b - a) * (1 / max(1, dist(a, b)))
            var x: [Double] = []
            for k in 0..<Bezel.N { for s in 2...9 {
                let c = a + (b - a) * (0.03 + 0.94 * Double(k) / Double(Bezel.N - 1)) + Pt(x: dir.y, y: -dir.x) * Double(s)
                if g.contains(c, 1) { x.append(Double(g.at(Float(c.x), Float(c.y)))) }
            } }
            x.sort()
            if x.count > 32 { v[i] = [Double?](repeating: x[x.count / 2], count: Bezel.N) }
        }
    }
    /// Unseen places borrow from the rest of the bezel.
    func levels(_ i: Int) -> [Double?] {
        let side = v[i].compactMap { $0 }
        let typical = side.count >= 16 ? median(side) : median(v.flatMap { $0.compactMap { $0 } })
        return v[i].map { $0 ?? typical }
    }
    func agreement(_ g: Gray, _ q: Quad) -> Double {
        var n = Bezel(); n.learn(g, q, rate: 1)
        var all = 0.0, ok = 0.0
        for i in 0..<4 {
            let l = levels(i)
            for k in 0..<Bezel.N { if let a = l[k], let b = n.v[i][k] { all += 1; ok += Bezel.match(b, a) } }
        }
        return all < 32 ? 1 : ok / all
    }
    func mean(_ i: Int) -> Double? {
        let k = v[i].compactMap { $0 }.sorted()
        return k.count < 16 ? nil : k[k.count / 2]
    }
}

/// High for a lit picture inside one even, darker surround.
func screenScore(_ g: Gray, _ q: Quad) -> Double {
    var side = [Double](repeating: 0, count: 4), known = [Bool](repeating: false, count: 4)
    var ring: [Double] = []
    let all = (0..<4).map { edgeEvidence(g, q, $0) }, frame = frameLevel(all)
    for (i, e) in all.enumerated() where e.count >= Bezel.N / 4 {
        known[i] = true
        side[i] = e.reduce(0) { $0 + ($1.isOuterEdge(frame) ? 0 : $1.score) } / Double(e.count)
        ring += e.map(\.out)
    }
    let s = (0..<4).filter { known[$0] }.map { side[$0] }
    guard s.count >= 2, ring.count >= Bezel.N else { return 0 }
    ring.sort()
    let m = ring[ring.count / 2]
    let even = ring.reduce(0.0) { $0 + Bezel.match($1, m) } / Double(ring.count)
    let mean = s.reduce(0, +) / Double(s.count)
    return mean * (0.3 + 0.7 * s.min()! / max(mean, 1e-9)) * (0.5 + 0.5 * even) * (s.count == 4 ? 1 : 0.8)
}

/// One place on a side: brightness just inside and just outside, and how clearly they differ.
struct Evidence {
    var near: Double, out: Double
    /// Dark inside and bright outside counts less.
    var score: Double {
        let d = near - out, x = abs(d) < 5 ? 0 : (abs(d) - 5) / (near + out + 12)
        return min(1, 1.6 * x) * (d > 0 ? 1 : 0.35)
    }
    var isLit: Bool { near > out && score > 0.25 }
    /// As dark as the frame inside and much brighter outside. Such a place lies on the outer edge of the frame.
    func isOuterEdge(_ frame: Double) -> Bool { 2 * abs(near - frame) < out - frame }
}

/// Brightness of the frame. The second darkest side counts, because the wall is outside a side that lies on the outer edge.
func frameLevel(_ sides: [[Evidence]]) -> Double {
    let m = sides.filter { $0.count >= Bezel.N / 4 }.compactMap { median($0.map(\.out)) }.sorted()
    return m.isEmpty ? 0 : m[(m.count - 1) / 2]
}

/// `N` places along side `i`, without those outside the picture.
func edgeEvidence(_ g: Gray, _ q: Quad, _ i: Int) -> [Evidence] {
    let a = q.p[i], b = q.p[(i + 1) % 4], dir = (b - a) * (1 / max(1, dist(a, b))), n = Pt(x: dir.y, y: -dir.x)
    var r: [Evidence] = []
    for k in 0..<Bezel.N {
        let c = a + (b - a) * (0.03 + 0.94 * Double(k) / Double(Bezel.N - 1))
        guard g.contains(c, 1), g.contains(c + n * 4, 0) else { continue }
        func level(_ s: Double) -> Double {
            var v: Float = 0
            for o in -1...1 { v += g.at(Float(c.x + n.x * s + dir.x * Double(o)), Float(c.y + n.y * s + dir.y * Double(o))) }
            return Double(v) / 3
        }
        r.append(Evidence(near: (level(-2) + level(-3)) / 2, out: (level(3) + level(4)) / 2))
    }
    return r
}

/// Between a dark picture and a dark frame there is no edge to see, so a side can end up on the outer edge of the frame, or on
/// no edge at all. Moves such sides to the line where the lit places of the screen end. Nil if no side moves.
func shrinkToScreen(_ g: Gray, _ s: Snap) -> Quad? {
    var q = s.quad, moved = false
    let all = (0..<4).map { edgeEvidence(g, q, $0) }, frame = frameLevel(all), reach = 0.14 * q.area.squareRoot()
    for (i, e) in all.enumerated() where e.count >= Bezel.N / 4 {
        let outer = e.filter { $0.isOuterEdge(frame) }.count * 2 > e.count
        guard outer || !s.found[i], let (s0, s1) = litBorder(g, q, i, frame, from: outer ? 5 : -14, to: outer ? reach : 14) else { continue }
        let j = (i + 1) % 4, a = q.p[i], b = q.p[j], dir = (b - a) * (1 / max(1, dist(a, b))), n = Pt(x: dir.y, y: -dir.x)
        let c = a - n * s0, d = b - n * s1
        guard let p0 = Edges.meet(c, d, q.p[(i + 3) % 4], a), let p1 = Edges.meet(c, d, b, q.p[(i + 2) % 4]) else { continue }
        q.p[i] = p0; q.p[j] = p1; moved = true
    }
    return moved && q.isConvex ? q : nil
}

/// How far inside of side `i` the picture ends, at both ends of the side.
func litBorder(_ g: Gray, _ q: Quad, _ i: Int, _ frame: Double, from: Double, to: Double) -> (Double, Double)? {
    let a = q.p[i], b = q.p[(i + 1) % 4], dir = (b - a) * (1 / max(1, dist(a, b))), n = Pt(x: dir.y, y: -dir.x)
    let M = 2 * Bezel.N, steps = Int(2 * (to - from))
    var ends: [(t: Double, s: Double)] = [], seen = 0   // the outermost lit place at each position
    for k in 0..<M {
        let t = (Double(k) + 0.5) / Double(M), c = a + (b - a) * t
        guard g.contains(c, 1) else { continue }
        seen += 1
        let v = (0...(steps + 16)).map { j -> Double in
            let p = c - n * (from + Double(j) / 2 - 4)
            var v: Float = 0
            for o in -1...1 { v += g.at(Float(p.x + dir.x * Double(o)), Float(p.y + dir.y * Double(o))) }
            return Double(v) / 3
        }
        // lit inside, and as dark as the frame outside
        guard let j = (8..<(steps + 9)).first(where: {
            let e = Evidence(near: (v[$0 + 4] + v[$0 + 6]) / 2, out: (v[$0 - 6] + v[$0 - 8]) / 2)
            return e.isLit && 2 * abs(e.out - frame) < e.near - frame
        }) else { continue }
        func rise(_ x: Int) -> Double { v[x + 1] - v[x - 1] }
        let steepest = (j...(j + 6)).max { rise($0) < rise($1) }!
        ends.append((t, from + Double(steepest) / 2 - 4))
    }
    // The frame is dark, so hardly anything lit may lie beyond the line. Few lit places leave the angle open;
    // the frame then counts as evenly wide.
    var best: (votes: Double, s0: Double, s1: Double)?
    for x in stride(from: from, through: to, by: 0.5) { for y in stride(from: max(from, x - 2 - 0.2 * abs(x)), through: min(to, x + 2 + 0.2 * abs(x)), by: 0.5) {
        var votes = -0.1 * abs(y - x), on = 0, beyond = 0
        for e in ends {
            let d = e.s - x - (y - x) * e.t
            if d < -1.5 { beyond += 1 } else if d < 1.5 { on += 1; votes += 1 - abs(d) / 1.5 }
        }
        if on * 32 >= seen, beyond * 50 <= seen, votes > (best?.votes ?? 0) { best = (votes, x, y) }
    } }
    return best.map { ($0.s0, $0.s1) }
}

/// Moves sides outward past title bars until the bezel is reached.
/// The strip gained must be clearly lit, so glare on the bezel does not count.
func growToBezel(_ g: Gray, _ q0: Quad) -> Quad {
    var q = q0
    let reach = 0.14 * q.area.squareRoot()
    for i in 0..<4 {
        let base = q
        var level = median(edgeEvidence(g, q, i).map(\.out)) ?? 0
        for o in stride(from: 6.0, through: reach, by: 6) {
            let u = base.p[(i + 1) % 4] - base.p[i], n = Pt(x: u.y, y: -u.x) * (o / max(1, hypot(u.x, u.y)))
            var t = base
            for (c, other) in [(i, (i + 3) % 4), ((i + 1) % 4, (i + 2) % 4)] {
                let e = base.p[c] - base.p[other], L = max(1e-6, (e.x * n.x + e.y * n.y) / o)
                t.p[c] = base.p[c] + e * (o / L)
            }
            let s = snap(g, t, R: 6)
            guard s.isScreen, s.quad.area > q.area * 1.005 else { continue }
            let e = edgeEvidence(g, s.quad, i)
            guard e.count >= Bezel.N / 4, let m = median(e.map(\.out)), m < level - 8 else { continue }
            let lit = e.filter { $0.score > 0.25 }.count
            if lit * 10 >= e.count * 7 { level = m; q = s.quad }
        }
    }
    return q
}

func median(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.sorted()[v.count / 2] }

// MARK: Detection

/// Extends the straight parts of the outline, which restores dark, rounded or covered corners.
func outlineQuads(_ pts: [Pt]) -> [Quad] {
    let s = pts.sorted { $0.x < $1.x || ($0.x == $1.x && $0.y < $1.y) }
    guard s.count >= 8 else { return [] }
    func chain(_ v: [Pt]) -> [Pt] {
        var h: [Pt] = []
        for p in v {
            while h.count >= 2, cross(h[h.count - 1] - h[h.count - 2], p - h[h.count - 1]) <= 0 { h.removeLast() }
            h.append(p)
        }
        return h
    }
    let hull = chain(s).dropLast() + chain(s.reversed()).dropLast()
    guard hull.count >= 4 else { return [] }
    var h = Array(hull)
    while h.count > 4 {
        var m = (Double.infinity, 0)
        for i in h.indices {
            let a = h[(i + h.count - 1) % h.count], b = h[(i + 1) % h.count]
            let d = abs(cross(b - a, h[i] - a)) / max(1e-9, dist(a, b))
            if d < m.0 { m = (d, i) }
        }
        if m.0 > 1.1 && h.count <= 12 { break }
        h.remove(at: m.1)
    }
    let n = h.count
    var hullArea = 0.0
    for i in 0..<n { hullArea += cross(h[i], h[(i + 1) % n]) / 2 }
    var found: [(Double, Quad)] = []
    for a in 0..<n { for b in (a + 1)..<n { for c in (b + 1)..<n { for d in (c + 1)..<n {
        let e = [a, b, c, d]
        var p: [Pt] = [], len = 0.0
        for k in 0..<4 {
            let i = e[(k + 3) % 4], j = e[k]
            let u = h[(i + 1) % n] - h[i], v = h[(j + 1) % n] - h[j], den = cross(u, v)
            len += hypot(v.x, v.y)
            if den < 0.2 * hypot(u.x, u.y) * hypot(v.x, v.y) { break }
            p.append(h[i] + u * (cross(h[j] - h[i], v) / den))
        }
        guard p.count == 4 else { continue }
        let q = Quad(p: p)
        guard q.isConvex, q.area < 1.5 * hullArea else { continue }
        var per = 0.0
        for k in 0..<4 { per += dist(p[k], p[(k + 1) % 4]) }
        found.append((len / per, Quad.ordered(p)))
    } } } }
    return found.sorted { $0.0 > $1.0 }.prefix(3).map { $0.1 }
}

func brightCandidates(_ g0: Gray) -> [Quad] {
    let g = g0.half().half(), n = g.w * g.h
    var hist = [Double](repeating: 0, count: 256)
    for i in 0..<n { hist[min(255, max(0, Int(g.d[i])))] += 1 }
    let tot = hist.enumerated().reduce(0.0) { $0 + Double($1.offset) * $1.element }
    var wB = 0.0, sB = 0.0, best = -1.0, otsu = 128.0
    for t in 0..<256 {
        wB += hist[t]; sB += Double(t) * hist[t]
        let wF = Double(n) - wB
        if wB == 0 || wF == 0 { continue }
        let v = wB * wF * pow(sB / wB - (tot - sB) / wF, 2)
        if v > best { best = v; otsu = Double(t) }
    }
    var out: [Quad] = []
    for f in [0.25, 0.4, 0.6, 0.8, 1.0, 1.25] {
        let th = Float(otsu * f)
        var seen = [Bool](repeating: false, count: n)
        var stack: [Int] = [], left = [Int](repeating: 0, count: g.h), right = left
        for s in 0..<n where !seen[s] && g.d[s] > th {
            for y in 0..<g.h { left[y] = Int.max; right[y] = -1 }
            seen[s] = true; stack.append(s)
            var cnt = 0
            var e = [Int](repeating: s, count: 4)
            var v = [Int.max, Int.min, Int.min, Int.max]
            while let i = stack.popLast() {
                cnt += 1
                let x = i % g.w, y = i / g.w
                left[y] = min(left[y], x); right[y] = max(right[y], x)
                if x + y < v[0] { v[0] = x + y; e[0] = i }
                if x - y > v[1] { v[1] = x - y; e[1] = i }
                if x + y > v[2] { v[2] = x + y; e[2] = i }
                if x - y < v[3] { v[3] = x - y; e[3] = i }
                if x > 0, !seen[i - 1], g.d[i - 1] > th { seen[i - 1] = true; stack.append(i - 1) }
                if x < g.w - 1, !seen[i + 1], g.d[i + 1] > th { seen[i + 1] = true; stack.append(i + 1) }
                if y > 0, !seen[i - g.w], g.d[i - g.w] > th { seen[i - g.w] = true; stack.append(i - g.w) }
                if y < g.h - 1, !seen[i + g.w], g.d[i + g.w] > th { seen[i + g.w] = true; stack.append(i + g.w) }
            }
            if Double(cnt) > 0.04 * Double(n) {
                out.append(Quad(p: e.map { Pt(x: Double($0 % g.w), y: Double($0 / g.w)) }).scaled(4, 4))
                var rim: [Pt] = []
                for y in 0..<g.h where right[y] >= 0 { rim.append(Pt(x: Double(left[y]), y: Double(y))); rim.append(Pt(x: Double(right[y]), y: Double(y))) }
                out += outlineQuads(rim).map { $0.scaled(4, 4) }
            }
        }
    }
    return out
}

struct Found { var quad: Quad; var score: Double }

func rating(_ g: Gray, _ q: Quad) -> Double {
    let out = q.p.map { max(-$0.x, $0.x - Double(g.w), -$0.y, $0.y - Double(g.h), 0) }.max()! / Double(max(g.w, g.h))
    return screenScore(g, q) * pow(min(max(q.area, 0) / Double(g.w * g.h), 1), 0.35) * exp(-2 * out)
}

func bestScreen(_ g: Gray, _ cands: [Quad]) -> Found? {
    var all: [Found] = [], tried: [Quad] = []
    let full = Double(g.w * g.h)
    func rate(_ q: Quad) {
        guard q.isConvex, q.area > 0.06 * full, q.area < 1.5 * full, !all.contains(where: { $0.quad.maxDistance(q) < 2 }) else { return }
        let v = rating(g, q)
        if v > 0.05 { all.append(Found(quad: q, score: v)) }
    }
    for c in cands where c.isConvex && !tried.contains(where: { $0.maxDistance(c) < 7 }) {
        tried.append(c)
        var s = snap(g, c, R: 14)
        if !s.isScreen { continue }
        s = snap(g, s.quad, R: 5)
        if s.isScreen { rate(shrinkToScreen(g, s) ?? s.quad) }
    }
    for f in all.sorted(by: { $0.score > $1.score }).prefix(3) { rate(growToBezel(g, f.quad)) }
    return all.max { $0.score < $1.score }
}

// MARK: Tracker

/// Call `add` for every frame in order, then `finish`.
final class ScreenTracker {
    private let detect: (Gray) -> Found?
    private let manual: Quad?
    private var quads: [Quad?] = []
    private var waiting: [Pyramid] = []
    private var prev: Pyramid?
    private var cur: Quad?
    private var lostFor = 0
    private var bezel = Bezel()
    private var since = 0        // first frame of the current track
    private var doubts = 0       // detections in a row that contradict the track
    private var usual = 0.0      // typical edge score, drops when the screen goes dark or is hidden
    private var clarity = 0.0    // best detection score
    private var agreed = 0       // last frame confirmed by a detection
    var trackedFrames: Int { quads.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }
    var frameCount: Int { quads.count }

    init(seed: Quad? = nil, detect: @escaping (Gray) -> Found?) { manual = seed; self.detect = detect }

    func add(_ g: Gray) {
        let P = Pyramid(g)
        defer { prev = P }
        let i = quads.count
        guard let q = cur, let pr = prev else {
            quads.append(nil)
            var found: Quad?
            if i == 0, let m = manual {
                var b = Bezel(); b.learnAround(g, m)
                var s = snap(g, m, R: 8, ref: b)
                if s.sides >= 2 { s = snap(g, s.quad, R: 4, ref: b) }
                found = s.sides >= 2 ? s.quad : m
            } else if i % 3 == 0, let f = detect(g) { found = f.quad; clarity = max(clarity, f.score) }
            if let f = found {
                quads[i] = f; cur = f; since = i - waiting.count; agreed = since
                bezel.learn(g, f, rate: 1)
                var b = f, later = P, back = bezel
                for k in stride(from: waiting.count - 1, through: 0, by: -1) {   // frames before the first detection
                    guard let e = step(later, waiting[k], b, &back) else { break }
                    quads[i - waiting.count + k] = e
                    b = e; later = waiting[k]
                }
                waiting = []
            } else {
                waiting.append(P)
                if waiting.count > 60 { waiting.removeFirst() }
            }
            return
        }
        if lostFor == 0, let n = step(pr, P, q, &bezel) { cur = n; quads.append(n); secondOpinion(g, i); return }
        lostFor += 1
        if lostFor % 3 == 1, let f = detect(g), f.score > 0.4 * clarity {
            let s = snap(g, f.quad, R: 10, ref: bezel)
            if s.isScreen { cur = s.quad; lostFor = 0; since = i; agreed = i; doubts = 0; usual = 0; quads.append(s.quad); return }
        }
        quads.append(nil)
    }

    /// Moves the track if fresh detections repeatedly find a better screen. Earlier frames can be corrected too,
    /// because both quads lie in the same plane.
    private func secondOpinion(_ g: Gray, _ i: Int) {
        let age = i - since
        guard manual == nil, let q = cur, age > 0, age < 20 ? age % 5 == 0 : (age % 20 == 0 || (doubts > 0 && age % 4 == 0)) else { return }
        guard let f = detect(g) else { doubts = 0; return }
        clarity = max(clarity, f.score)
        guard f.quad.maxDistance(q) > 0.03 * q.area.squareRoot(), f.score > 1.15 * rating(g, q) else { doubts = 0; agreed = i; return }
        doubts += 1
        guard doubts >= 3 else { return }
        doubts = 0
        let unit = [Pt(x: 0, y: 0), Pt(x: 1, y: 0), Pt(x: 1, y: 1), Pt(x: 0, y: 1)]
        if let inv = Homography.fit(q.p, unit) {
            let t = f.quad.map(inv.apply), from = max(since, agreed)
            for k in from..<i {
                // never confirmed: wrong from the start. Otherwise it drifted since then.
                let a = agreed > since ? Double(k - from) / Double(i - from) : 1
                var part = t
                for j in 0..<4 { part.p[j] = unit[j] + (t.p[j] - unit[j]) * a }
                if let o = quads[k], let h = Homography.fit(unit, o.p) { quads[k] = part.map(h.apply) }
            }
        }
        quads[i] = f.quad; cur = f.quad; agreed = i
        bezel = Bezel(); bezel.learn(g, f.quad, rate: 1)
    }

    private func step(_ A: Pyramid, _ B: Pyramid, _ q: Quad, _ bz: inout Bezel) -> Quad? {
        let g = B.l[0]
        let f = features(A.l[0], in: q)
        var to = [Pt?](repeating: nil, count: f.count)
        to.withUnsafeMutableBufferPointer { buf in
            let out = UnsafeMutableBufferPointer(rebasing: buf[...])
            DispatchQueue.concurrentPerform(iterations: f.count) { k in
                if let t = lucasKanade(A, B, f[k]), let r = lucasKanade(B, A, t), dist(r, f[k]) < 0.8 { out[k] = t }
            }
        }
        var a: [Pt] = [], b: [Pt] = [], ea: [Pt] = [], eb: [Pt] = []
        let band = 0.05 * q.area.squareRoot()
        for k in f.indices {
            guard let t = to[k] else { continue }
            a.append(f[k]); b.append(t)
            let d = (0..<4).map { i -> Double in
                let u = q.p[(i + 1) % 4] - q.p[i]
                return abs(cross(u, f[k] - q.p[i])) / max(1, hypot(u.x, u.y))
            }.min()!
            if d < band { ea.append(f[k]); eb.append(t) }
        }
        // the points must surround the visible part of the screen
        let vx = q.p.map { min(max($0.x, 0), Double(g.w)) }, vy = q.p.map { min(max($0.y, 0), Double(g.h)) }
        func covers(_ s: [Pt]) -> Bool {
            guard s.count >= 8 else { return false }
            let x = s.map(\.x), y = s.map(\.y)
            return x.max()! - x.min()! > 0.75 * (vx.max()! - vx.min()!) && y.max()! - y.min()! > 0.75 * (vy.max()! - vy.min()!)
                && s.filter { $0.x < (vx.max()! + vx.min()!) / 2 }.count * 5 > s.count
                && s.filter { $0.x > (vx.max()! + vx.min()!) / 2 }.count * 5 > s.count
        }
        var guesses: [Quad] = []
        if let h = Homography.ransac(a, b, tol: 1.2) { guesses.append(q.map(h.apply)) }
        if covers(ea), let h = Homography.ransac(ea, eb, tol: 1.2) { guesses.append(q.map(h.apply)) }   // immune to moving content
        let outside = f.indices.filter { k in to[k] != nil && (0..<4).contains { cross(q.p[($0 + 1) % 4] - q.p[$0], f[k] - q.p[$0]) < 0 } }
        if covers(outside.map { f[$0] }), let h = Homography.ransac(outside.map { f[$0] }, outside.map { to[$0]! }, tol: 1.2) { guesses.append(q.map(h.apply)) }
        guesses.append(q)
        var best: Snap?
        for (k, c) in guesses.enumerated() where c.isConvex {
            let r = c.area / q.area
            if r < 0.7 || r > 1.4 { continue }
            var s = snap(g, c, R: 6, ref: bz, follow: true)
            s.score *= bz.agreement(g, s.quad)
            let fix = c.maxDistance(s.quad)
            let held = s.found.filter { $0 }.count   // includes sides with only a short line
            s.score *= pow(0.6, Double(4 - held)) * pow(0.75, Double(held - s.sides)) * (0.8 + 0.2 * exp(-fix * fix / 8))
            if k == guesses.count - 1 { s.score *= 0.9 }
            if s.score > (best?.score ?? 0) { best = s }
        }
        guard let s = best, s.sides >= 2, s.score > 0.2 * usual else {
            // edges not visible: rely on motion alone
            guard let h = Homography.ransac(a, b, tol: 1.2) else { return nil }
            let n = a.indices.reduce(0) { $0 + (dist(h.apply(a[$1]), b[$1]) < 1.2 ? 1 : 0) }
            let m = q.map(h.apply), r = m.area / q.area
            let mid = (m.p[0] + m.p[1] + m.p[2] + m.p[3]) * 0.25
            return n >= 40 && n * 2 > f.count && m.isConvex && r > 0.8 && r < 1.25 && g.contains(mid, 0) ? m : nil
        }
        let r = s.quad.area / q.area
        guard r > 0.7 && r < 1.4 else { return nil }
        usual = usual == 0 ? s.score : usual + (s.score - usual) * 0.05
        bz.learn(g, s.quad, rate: 0.03, sides: s.found)
        return s.quad
    }

    func finish() -> [Quad]? {
        let known = quads.indices.filter { quads[$0] != nil }
        guard let first = known.first, let last = known.last else { return nil }
        var full: [Quad] = []
        var k = 0
        for i in quads.indices {
            if let q = quads[i] { full.append(q); continue }
            if i < first { full.append(quads[first]!); continue }
            if i > last { full.append(quads[last]!); continue }
            while known[k + 1] < i { k += 1 }
            let a = known[k], b = known[k + 1], t = Double(i - a) / Double(b - a)
            let A = quads[a]!, B = quads[b]!
            full.append(Quad(p: (0..<4).map { A.p[$0] * (1 - t) + B.p[$0] * t }))
        }
        let c = [-3.0, 12, 17, 12, -3].map { $0 / 35 }   // Savitzky-Golay: follows shake, drops jitter
        return full.indices.map { i in
            if i < 2 || i + 2 >= full.count { return full[i] }
            return Quad(p: (0..<4).map { j in
                var s = Pt(x: 0, y: 0)
                for o in 0..<5 { s = s + full[i + o - 2].p[j] * c[o] }
                return s
            })
        }
    }
}

/// Carries hand placed corners through the clip. Within `tol` pixels the measured corner is more precise and stays.
func honour(_ placed: Quad, _ quads: [Quad], tol: Double) -> [Quad] {
    let unit = [Pt(x: 0, y: 0), Pt(x: 1, y: 0), Pt(x: 1, y: 1), Pt(x: 0, y: 1)]
    guard let first = quads.first, let inv = Homography.fit(first.p, unit) else { return quads }
    var target = unit, moved = false
    for i in 0..<4 where dist(placed.p[i], first.p[i]) > tol { target[i] = inv.apply(placed.p[i]); moved = true }
    if !moved { return quads }
    return quads.map { q in
        guard let h = Homography.fit(unit, q.p) else { return q }
        return Quad(p: target.map(h.apply))
    }
}

// MARK: Output geometry

/// Width / height of the rectangle that a camera with focal length f and centre c sees as `q`.
func frameAspect(_ q: Quad, f: Double, c: Pt) -> Double? {
    let unit = [Pt(x: 0, y: 0), Pt(x: 1, y: 0), Pt(x: 1, y: 1), Pt(x: 0, y: 1)]
    let n: Quad = q.map { (p: Pt) -> Pt in (p - c) * (1 / f) }
    guard let H = Homography.fit(unit, n.p) else { return nil }
    let a: Double = hypot(hypot(H.m[0], H.m[3]), H.m[6])
    let b: Double = hypot(hypot(H.m[1], H.m[4]), H.m[7])
    return a / b
}

/// Without a focal length, a typical phone camera is assumed.
func estimateAspect(_ quads: [Quad], w: Int, h: Int, focal: Double? = nil) -> Double {
    let f = focal ?? 0.83 * Double(max(w, h)), c = Pt(x: Double(w - 1) / 2, y: Double(h - 1) / 2)
    var v: [Double] = []
    for i in stride(from: 0, to: quads.count, by: max(1, quads.count / 200)) {
        if let a = frameAspect(quads[i], f: f, c: c) { v.append(a) }
    }
    v.sort()
    let r: Double = v.isEmpty ? 16.0 / 9 : v[v.count / 2]
    let wide: [Double] = [16.0 / 9, 16.0 / 10, 1.547, 3.0 / 2, 4.0 / 3, 21.0 / 9, 19.5 / 9]
    var near = r, gap = 0.035
    for w in wide {
        for x in [w, 1 / w] where abs(log(x / r)) < gap { gap = abs(log(x / r)); near = x }
    }
    return near
}

func outputSize(_ quads: [Quad], aspect: Double) -> (Int, Int) {
    let areas = quads.map(\.area).sorted()
    var h = (areas[areas.count / 2] / aspect).squareRoot(), w = h * aspect
    let k = min(1, 3840 / max(w, h))
    w *= k; h *= k
    return (max(64, Int((w / 2).rounded()) * 2), max(64, Int((h / 2).rounded()) * 2))
}

// MARK: Warp

/// Catmull-Rom resampling of `quad` to W x H. `trim` removes the blurred border, `margin` adds surroundings, both as a share
/// of the screen size. `outside` is the grey for places the camera did not film.
func warp(_ src: UnsafePointer<UInt8>, _ sw: Int, _ sh: Int, _ ss: Int, quad: Quad, bend: Bend, trim: Double,
          _ dst: UnsafeMutablePointer<UInt8>, _ W: Int, _ H: Int, _ ds: Int, margin: Double = 0, outside: Float = 0) {
    let corners = [Pt(x: 0, y: 0), Pt(x: 1, y: 0), Pt(x: 1, y: 1), Pt(x: 0, y: 1)]
    guard let h = Homography.fit(corners, quad.p) else { return }
    let r = (Double(W) / Double(H)).squareRoot(), tu = trim / r, tv = trim * r
    let m = h.m
    @inline(__always) func wt(_ t: Float) -> (Float, Float, Float, Float) {
        let a: Float = ((-0.5 * t + 1) * t - 0.5) * t
        let b: Float = (1.5 * t - 2.5) * t * t + 1
        let c: Float = ((-1.5 * t + 2) * t + 0.5) * t
        let d: Float = (0.5 * t - 0.5) * t * t
        return (a, b, c, d)
    }
    @inline(__always) func px(_ p: UnsafePointer<UInt8>) -> SIMD4<Float> {
        SIMD4(Float(p[0]), Float(p[1]), Float(p[2]), 255)
    }
    DispatchQueue.concurrentPerform(iterations: H) { y in
        let v0 = tv + (1 - 2 * tv) * ((Double(y) + 0.5) / Double(H) * (1 + 2 * margin) - margin)
        var o = dst + y * ds
        for x in 0..<W {
            let u0 = tu + (1 - 2 * tu) * ((Double(x) + 0.5) / Double(W) * (1 + 2 * margin) - margin)
            let b = bend.apply(u0, v0), u = b.x, v = b.y
            let z = m[6] * u + m[7] * v + m[8]
            let sx = (m[0] * u + m[1] * v + m[2]) / z, sy = (m[3] * u + m[4] * v + m[5]) / z
            var c = SIMD4<Float>(outside, outside, outside, 255)
            if sx > -0.5, sy > -0.5, sx < Double(sw) - 0.5, sy < Double(sh) - 0.5 {
                let fx = sx.rounded(.down), fy = sy.rounded(.down)
                let ix = Int(fx), iy = Int(fy)
                let a = wt(Float(sx - fx)), b = wt(Float(sy - fy))
                let x0 = max(0, ix - 1) * 4, x1 = max(0, ix) * 4, x2 = min(sw - 1, ix + 1) * 4, x3 = min(sw - 1, ix + 2) * 4
                @inline(__always) func row(_ yy: Int) -> SIMD4<Float> {
                    let r = src + min(max(yy, 0), sh - 1) * ss
                    let l = px(r + x0) * a.0 + px(r + x1) * a.1
                    return l + px(r + x2) * a.2 + px(r + x3) * a.3
                }
                let top = row(iy - 1) * b.0 + row(iy) * b.1
                c = top + row(iy + 1) * b.2 + row(iy + 2) * b.3
                c = c.clamped(lowerBound: SIMD4(repeating: 0), upperBound: SIMD4(repeating: 255))
            }
            o[0] = UInt8(c[0] + 0.5); o[1] = UInt8(c[1] + 0.5); o[2] = UInt8(c[2] + 0.5); o[3] = 255
            o += 4
        }
    }
}
