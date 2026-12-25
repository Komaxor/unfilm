// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

struct CornerScreen: View {
    @ObservedObject var job: Job
    let image: CGImage

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Text(job.screenFound ? "Drag the points to the corners of the picture"
                                     : "No screen was found. Drag the four points to its corners").font(.headline)
                if job.cornersAreUsable {
                    Text("Arrow keys move the last point by 1 pixel, with Shift by 10.").foregroundColor(.secondary)
                } else {
                    Text("The points overlap or form a dent. Spread them out around the picture.").foregroundColor(.orange)
                }
            }
            CornerEditor(image: image, corners: $job.corners) { job.record($0, key: $1) }
            HStack {
                HistoryButtons(job: job, what: "the last move")
                Button("Reset") { job.resetCorners() }.disabled(!job.canReset).help("Back to the corners you started with")
                Spacer()
                Button("Cancel") { job.cancelEdit() }.keyboardShortcut(.cancelAction).help("Leave without changing anything (Esc)")
                Button("Apply") { job.applyCorners() }.keyboardShortcut(.defaultAction).disabled(!job.canApply)
                    .help("Use these corners for the whole video and check the result (Return)")
            }
        }
    }
}

struct CornerEditor: View {
    let image: CGImage
    @Binding var corners: [CGPoint]
    /// Previous corners, and the corner number if an arrow key moves it.
    let record: ([CGPoint], Int?) -> Void
    @State private var selected: Int?            // moved by the arrow keys
    @State private var grabbed: Int?
    @State private var origin = CGPoint.zero     // pointer when the drag began
    @State private var before: [CGPoint] = []    // corners when the drag began
    @State private var zoomed: Int?
    @State private var cursor: CGPoint?          // nil after an arrow key

    private static let lensSize: CGFloat = 200
    private static let arrows: [(KeyEquivalent, CGFloat, CGFloat)] = [
        (.leftArrow, -1, 0), (.rightArrow, 1, 0), (.upArrow, 0, -1), (.downArrow, 0, 1)]

    /// Image pixels to view points. Whole numbers are pixel centres.
    private struct Fit {
        let k: CGFloat, ox: CGFloat, oy: CGFloat
        func place(_ c: CGPoint) -> CGPoint { CGPoint(x: ox + (c.x + 0.5) * k, y: oy + (c.y + 0.5) * k) }
    }

    var body: some View {
        GeometryReader { geo in
            let w = CGFloat(image.width), h = CGFloat(image.height)
            // room for corners outside the frame
            let k = min(geo.size.width / (w * 1.2), geo.size.height / (h * 1.2))
            let fit = Fit(k: k, ox: (geo.size.width - w * k) / 2, oy: (geo.size.height - h * k) / 2)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable()
                    .frame(width: w * k, height: h * k)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                Path { p in
                    guard corners.count == 4 else { return }
                    p.addLines(corners.map(fit.place))
                    p.closeSubpath()
                }
                .stroke(Color.yellow, lineWidth: 1.5)
                ForEach(corners.indices, id: \.self) { i in handle(i, fit) }
                if let i = zoomed, i < corners.count {
                    lens(i, fit).position(lensCentre(cursor ?? fit.place(corners[i]), geo.size))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in hover(phase, fit) }
            .coordinateSpace(name: "editor")
        }
        .background(keys)
    }

    private func handle(_ i: Int, _ fit: Fit) -> some View {
        ZStack {
            Circle().fill(Color.yellow.opacity(selected == i ? 0.45 : 0.2)).frame(width: 26, height: 26)
            Circle().stroke(Color.yellow, lineWidth: 2).frame(width: 26, height: 26)
            Circle().fill(Color.red).frame(width: 3, height: 3)
        }
        .contentShape(Circle())
        .position(fit.place(corners[i]))
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("editor"))
            .onChanged { v in
                if grabbed != i || origin != v.startLocation {
                    grabbed = i; selected = i; origin = v.startLocation; before = corners
                }
                let from = before[i]
                corners[i] = CGPoint(x: from.x + v.translation.width / fit.k, y: from.y + v.translation.height / fit.k)
                zoomed = i
                cursor = v.location
            }
            .onEnded { _ in
                grabbed = nil
                if corners != before { record(before, nil) }
            })
    }

    private func hover(_ phase: HoverPhase, _ fit: Fit) {
        guard grabbed == nil else { return }
        guard case .active(let p) = phase else { zoomed = nil; return }
        var best: (Int, CGFloat)?
        for i in corners.indices {
            let c = fit.place(corners[i]), d = hypot(c.x - p.x, c.y - p.y)
            if d < 36, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        zoomed = best?.0
        cursor = p
    }

    private func lensCentre(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        let half = CornerEditor.lensSize / 2, gap: CGFloat = 28
        let right = p.x + gap + 2 * half <= size.width
        return CGPoint(x: right ? p.x + gap + half : p.x - gap - half,
                       y: min(max(p.y, half), max(half, size.height - half)))
    }

    private func lens(_ i: Int, _ fit: Fit) -> some View {
        let side = CornerEditor.lensSize, c = corners[i]
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let z = max(4 * min(2, 1920 / max(w, h)), 4 * fit.k)   // points per image pixel
        let reach = side / 2 / z + 1
        let wish = CGRect(x: c.x + 0.5 - reach, y: c.y + 0.5 - reach, width: 2 * reach, height: 2 * reach)
        let area = wish.integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        let part: CGImage? = area.isEmpty ? nil : image.cropping(to: area)
        let mid = CGPoint(x: side / 2, y: side / 2)
        let before = corners[(i + 3) % 4], after = corners[(i + 1) % 4]
        return ZStack {
            Color.black
            if let part = part {
                Image(decorative: part, scale: 1).resizable().interpolation(.none)
                    .frame(width: area.width * z, height: area.height * z)
                    .position(x: mid.x + (area.midX - c.x - 0.5) * z, y: mid.y + (area.midY - c.y - 0.5) * z)
            }
            Path { p in
                p.addLines([CGPoint(x: mid.x + (before.x - c.x) * z, y: mid.y + (before.y - c.y) * z), mid,
                            CGPoint(x: mid.x + (after.x - c.x) * z, y: mid.y + (after.y - c.y) * z)])
            }
            .stroke(Color.yellow, lineWidth: 1)
            Circle().stroke(Color.red, lineWidth: 1).frame(width: 14, height: 14)
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white, lineWidth: 1.5))
        .shadow(radius: 6)
        .allowsHitTesting(false)
    }

    /// Invisible buttons for the arrow keys.
    private var keys: some View {
        ForEach(0..<8, id: \.self) { n in
            let a = CornerEditor.arrows[n % 4], step: CGFloat = n < 4 ? 1 : 10
            Button("") { nudge(a.1 * step, a.2 * step) }
                .keyboardShortcut(a.0, modifiers: n < 4 ? [] : .shift)
                .opacity(0)
        }
    }
    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        guard let i = selected, i < corners.count, grabbed == nil else { return }
        record(corners, i)
        corners[i].x += dx
        corners[i].y += dy
        zoomed = i
        cursor = nil
    }
}
