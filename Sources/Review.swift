// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

import AVFoundation
import AppKit
import SwiftUI

final class CheckPlayer: ObservableObject {
    static let margin = 0.05   // share of the picture shown beyond each edge
    @Published private(set) var image: CGImage?
    @Published private(set) var frame = 0
    @Published private(set) var playing = false
    let width: Int, height: Int   // margin included
    var frameCount: Int { track.times.count }
    var seconds: Double { track.times[frame].seconds }

    private let track: TrackResult
    private let item: AVPlayerItem
    private let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private let queue = DispatchQueue(label: "unfilm.review", qos: .userInitiated)
    private var timer: Timer?
    private var rendering = false
    private var seeking = false
    private var wanted: Int?      // latest position asked for during a seek
    private var autoplay = true
    private var first: Int?       // frame to begin with

    init(_ url: URL, _ track: TrackResult) throws {
        guard !track.times.isEmpty, !track.quads.isEmpty else { throw AppError("There is nothing to play.") }
        let asset = AVURLAsset(url: url)
        let (comp, _) = try uprightComposition(asset)   // same frames as the export
        let (w, h) = outputSize(track, comp)
        let full = 1 + 2 * CheckPlayer.margin
        let k = min(1, 2048 / (Double(max(w, h)) * full))
        width = max(64, Int((Double(w) * full * k).rounded()))
        height = max(64, Int((Double(h) * full * k).rounded()))
        self.track = track
        item = AVPlayerItem(asset: asset)
        item.videoComposition = comp
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)])
        item.add(output)
        player = AVPlayer(playerItem: item)
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if let n = first { go(to: n); first = nil }
        if autoplay { player.play() }
    }
    func resume(like old: CheckPlayer) {
        first = old.frame
        autoplay = old.playing
    }
    func stop() {
        guard timer != nil else { return }
        autoplay = player.rate != 0
        timer?.invalidate()
        timer = nil
        player.pause()
    }
    func toggle() {
        if player.rate != 0 { player.pause(); return }
        if frame >= frameCount - 1 { go(to: 0) }
        player.play()
    }
    func step(_ n: Int) {
        player.pause()
        go(to: (wanted ?? frame) + n)
    }
    func scrub(to n: Int) {
        player.pause()
        go(to: n)
    }

    private func go(to n: Int) {
        let n = min(max(n, 0), frameCount - 1)
        frame = n
        wanted = n
        if !seeking { seek() }
    }
    private func seek() {
        // not loaded yet: tick() tries again
        guard let n = wanted, item.status == .readyToPlay else { return }
        seeking = true
        // a quarter into the frame, so that rounding cannot select the previous one
        let next = track.times[min(n + 1, frameCount - 1)], length = max(0, next.seconds - track.times[n].seconds)
        let t = CMTimeAdd(track.times[n], CMTime(seconds: length / 4, preferredTimescale: 90000))
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            DispatchQueue.main.async { self.arrived(n) }
        }
    }
    private func arrived(_ n: Int) {
        seeking = false
        if wanted == n { wanted = nil } else { seek() }
    }

    private func tick() {
        let moving = player.rate != 0
        if moving != playing { playing = moving }
        if wanted != nil && !seeking { seek() }
        guard !rendering else { return }
        let now = item.currentTime()
        guard output.hasNewPixelBuffer(forItemTime: now) else { return }
        var shown = CMTime.invalid
        guard let b = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &shown) else { return }
        let n = track.index(at: shown.isNumeric ? shown.seconds : now.seconds)
        rendering = true
        queue.async {
            let img = self.render(b, n)
            DispatchQueue.main.async { self.show(img, n) }
        }
    }
    private func show(_ img: CGImage?, _ n: Int) {
        rendering = false
        if let i = img { image = i }
        if wanted == nil, frame != n { frame = n }
    }

    private func render(_ b: CVPixelBuffer, _ n: Int) -> CGImage? {
        let W = width, H = height, row = W * 4
        guard let data = NSMutableData(length: row * H) else { return nil }
        let out = data.mutableBytes.assumingMemoryBound(to: UInt8.self)
        let q = track.quads[min(n, track.quads.count - 1)]
        withPixels(b) { p, w, h, s in
            warp(p, w, h, s, quad: q, bend: track.bend, trim: track.trim, out, W, H, row, margin: CheckPlayer.margin, outside: 70)
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct ReviewScreen: View {
    @ObservedObject var job: Job
    @ObservedObject var player: CheckPlayer
    let saveAs: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(job.source?.lastPathComponent ?? "").font(.headline).lineLimit(1)
                Spacer()
                if job.showCut { Toggle("Red lines", isOn: $job.showLines).help("Hide the lines to see what lies directly beside the edge") }
                Picker("", selection: $job.showCut) {
                    Text("Crop check").tag(true)
                    Text("Final picture").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 210)
            }
            picture
            if job.lost > 0.03 {
                Text("The screen could not be followed in \(Int((job.lost * 100).rounded()))% of the frames. Check those parts.")
                    .foregroundColor(.orange)
            } else {
                Text(job.showCut ? "The red line is the crop edge. Everything outside it is cut off." : "This is the picture that will be saved.")
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 12) {
                Button { player.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                    .keyboardShortcut(.leftArrow, modifiers: []).help("One frame back (←)")
                Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 16) }
                    .keyboardShortcut(.space, modifiers: []).help("Play or pause (Space)")
                Button { player.step(1) } label: { Image(systemName: "forward.frame.fill") }
                    .keyboardShortcut(.rightArrow, modifiers: []).help("One frame forward (→)")
                Slider(value: position, in: 0...Double(max(1, player.frameCount - 1)))
                Text(String(format: "Frame %d of %d, %.2f s", player.frame + 1, player.frameCount, player.seconds))
                    .font(.system(.body, design: .monospaced))
            }
            HStack {
                Button("Close") { job.close() }.keyboardShortcut(.cancelAction).help("Leave this video (Esc)")
                if job.hasHistory { HistoryButtons(job: job, what: "the last corner correction") }
                Spacer()
                Button("Adjust corners") { job.edit() }
                Button("Save as…") { saveAs() }.help("Choose name and folder (⇧⌘S)")
                Button(job.unsaved ? "Save" : "Saved") { job.save() }.keyboardShortcut(.defaultAction).disabled(!job.canSave)
                    .help("Save next to the original video (Return)")
            }
        }
        .onAppear { player.start() }
        .onDisappear { player.stop() }
    }

    private var position: Binding<Double> {
        Binding(get: { Double(player.frame) }, set: { player.scrub(to: Int($0.rounded())) })
    }

    private var picture: some View {
        GeometryReader { geo in
            let full = 1 + 2 * CGFloat(CheckPlayer.margin), line: CGFloat = 1
            let w = CGFloat(player.width) / full, h = CGFloat(player.height) / full
            let share = job.showCut ? full : 1
            let k = min(geo.size.width / (w * share), geo.size.height / (h * share))
            ZStack {
                if let img = player.image {
                    Image(decorative: img, scale: 1).resizable()
                        .frame(width: w * full * k, height: h * full * k)
                }
                if job.showCut && job.showLines {
                    // just outside the crop, so it covers nothing that is kept
                    Rectangle().stroke(Color.red, lineWidth: line)
                        .frame(width: w * k + line, height: h * k + line)
                }
            }
            .frame(width: w * share * k, height: h * share * k)
            .clipped()
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
