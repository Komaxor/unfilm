// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

// All state changes happen on the main thread.
import SwiftUI
import AVFoundation

final class Job: ObservableObject {
    enum State {
        case idle
        case working(String, Double)
        case corners(CGImage)
        case review(CheckPlayer)
        case done(URL)
        case failed(String)
    }
    enum Question {
        case discard
        case open(URL, Bool)
        case replace(URL)
        case problem(String, String)

        var title: String {
            switch self {
            case .discard: return "Close without saving?"
            case .open: return "Open another video without saving this one?"
            case .replace(let u): return "Replace “\(u.lastPathComponent)”?"
            case .problem(let title, _): return title
            }
        }
        var message: String {
            switch self {
            case .discard, .open: return "The straightened video has not been saved. The original stays as it is."
            case .replace: return "You already saved this video with the earlier corners."
            case .problem(_, let text): return text
            }
        }
    }

    @Published private(set) var state = State.idle
    @Published var question: Question?
    @Published var showCut = true
    @Published var showLines = true
    @Published var corners: [CGPoint] = []         // full resolution pixels, first frame
    @Published private var past: [[CGPoint]] = []
    @Published private var future: [[CGPoint]] = []
    @Published private var tracks: [TrackResult] = []   // one per applied correction
    @Published private var undone: [TrackResult] = []
    @Published private var savedID: UUID?

    private(set) var source: URL?
    private var imported = false
    private var saved: URL?
    private var firstImage: CGImage?
    private var entry: [CGPoint] = []              // corners when the editor was opened
    private var editorBack = State.idle            // where Cancel leads
    private var lastKey: (Int, Date)?
    private var flag = CancelFlag()

    // MARK: What is possible now

    var isBusy: Bool { if case .working = state { return true }; return false }
    var isReviewing: Bool { if case .review = state { return true }; return false }
    var isEditing: Bool { if case .corners = state { return true }; return false }
    var unsaved: Bool { tracks.last.map { $0.id != savedID } ?? false }
    var canSave: Bool { isReviewing && unsaved }
    var canUndo: Bool { isEditing ? !past.isEmpty : isReviewing && tracks.count > 1 }
    var canRedo: Bool { isEditing ? !future.isEmpty : isReviewing && !undone.isEmpty }
    var canReset: Bool { isEditing && corners != entry }
    var hasHistory: Bool { tracks.count > 1 || !undone.isEmpty }
    var screenFound: Bool { !tracks.isEmpty }
    var cornersAreUsable: Bool { corners.count == 4 && placed.isConvex }
    var canApply: Bool { isEditing && cornersAreUsable && (screenFound || corners != entry) }
    var lost: Double { 1 - (tracks.last?.tracked ?? 1) }
    var defaultURL: URL? { source.map { outputURL(for: $0, imported: imported) } }
    var suggestedURL: URL? { saved ?? defaultURL }

    private var placed: Quad { Quad.ordered(corners.map { Pt(x: Double($0.x), y: Double($0.y)) }) }

    // MARK: Opening and closing

    func open(_ url: URL, imported: Bool = false) {
        guard !isBusy else { return }
        if unsaved { question = .open(url, imported) } else { begin(url, imported: imported) }
    }
    func begin(_ url: URL, imported: Bool) {
        guard !isBusy else { return }
        reset()
        source = url; self.imported = imported
        follow(seed: nil)
    }
    func close() {
        guard !isBusy else { return }
        if unsaved { question = .discard } else { reset() }
    }
    func reset() {
        state = .idle
        tracks = []; undone = []; past = []; future = []; corners = []; entry = []
        source = nil; saved = nil; savedID = nil; firstImage = nil; lastKey = nil
    }
    func fail(_ text: String) { state = .failed(text) }

    func cancel() { flag.set() }

    private func work(_ text: String, back: State, problem: String, _ body: @escaping (CancelFlag, @escaping (String, Double) -> Void) throws -> () -> Void) {
        let f = CancelFlag()
        flag = f
        state = .working(text, 0)
        DispatchQueue.global(qos: .userInitiated).async {
            var last = -1.0
            func report(_ s: String, _ v: Double) {
                if abs(v - last) >= 0.005 {
                    last = v
                    DispatchQueue.main.async { self.state = .working(s, v) }
                }
            }
            do {
                let finish = try body(f, report)
                DispatchQueue.main.async { finish() }
            } catch is Cancelled {
                DispatchQueue.main.async { self.state = back }
            } catch {
                let text = error.localizedDescription
                DispatchQueue.main.async {
                    if case .idle = back { self.state = .failed(text) } else { self.state = back; self.question = .problem(problem, text) }
                }
            }
        }
    }

    private func follow(seed: Quad?) {
        guard let url = source else { return }
        work("Finding the screen", back: state, problem: "The corners could not be applied") { f, report in
            let t = try trackScreen(url, seed: seed, cancel: f) { v in
                report(v < 0.6 ? "Following the screen" : "Measuring the edges", v)
            }
            if f.isSet { throw Cancelled() }
            return {
                if let t = t {
                    self.tracks.append(t); self.undone = []
                    self.review()
                } else { self.openEditor(back: .idle) }
            }
        }
    }

    // MARK: Review

    private func review(like old: CheckPlayer? = nil) {
        guard let url = source, let t = tracks.last else { state = .idle; return }
        do {
            let p = try CheckPlayer(url, t)
            if let o = old { p.resume(like: o) }
            state = .review(p)
        } catch { state = .failed(error.localizedDescription) }
    }

    // MARK: Corners

    func edit() {
        guard isReviewing else { return }
        openEditor(back: state)
    }
    private func openEditor(back: State) {
        guard let url = source else { return }
        if let img = firstImage { showEditor(img, back); return }
        work("Loading the first frame", back: back, problem: "The first frame could not be shown") { f, _ in
            let img = try firstFrame(url)
            if f.isSet { throw Cancelled() }
            return { self.firstImage = img; self.showEditor(img, back) }
        }
    }
    private func showEditor(_ img: CGImage, _ back: State) {
        let w = CGFloat(img.width), h = CGFloat(img.height)
        if let q = tracks.last?.quads.first {
            corners = q.p.map { CGPoint(x: $0.x, y: $0.y) }
        } else {
            corners = [CGPoint(x: w * 0.2, y: h * 0.2), CGPoint(x: w * 0.8, y: h * 0.2),
                       CGPoint(x: w * 0.8, y: h * 0.8), CGPoint(x: w * 0.2, y: h * 0.8)]
        }
        entry = corners; past = []; future = []; lastKey = nil
        editorBack = back
        state = .corners(img)
    }
    /// A quick run of arrow keys on one corner is a single step.
    func record(_ before: [CGPoint], key: Int? = nil) {
        let now = Date(), run = key != nil && lastKey?.0 == key && now.timeIntervalSince(lastKey?.1 ?? .distantPast) < 1
        lastKey = key.map { ($0, now) }
        if run { return }
        past.append(before)
        future = []
    }
    func resetCorners() {
        guard canReset else { return }
        record(corners)
        corners = entry
    }
    func applyCorners() {
        guard canApply else { return }
        if corners == entry { cancelEdit() } else { follow(seed: placed) }
    }
    func cancelEdit() {
        guard isEditing else { return }
        if screenFound { state = editorBack } else { reset() }
    }

    // MARK: Undo

    func undo() {
        guard canUndo else { return }
        lastKey = nil
        if case .review(let p) = state {
            undone.append(tracks.removeLast())
            review(like: p)
        } else {
            future.append(corners)
            corners = past.removeLast()
        }
    }
    func redo() {
        guard canRedo else { return }
        lastKey = nil
        if case .review(let p) = state {
            tracks.append(undone.removeLast())
            review(like: p)
        } else {
            past.append(corners)
            corners = future.removeLast()
        }
    }

    // MARK: Saving

    func save() {
        guard canSave, let url = defaultURL else { return }
        if let s = saved, FileManager.default.fileExists(atPath: s.path) { question = .replace(s) } else { write(to: url) }
    }
    /// Writes to a temporary file, so an interrupted save never damages an existing video.
    func write(to target: URL) {
        guard isReviewing, let url = source, let t = tracks.last else { return }
        let same = target.standardizedFileURL.path.lowercased() == url.standardizedFileURL.path.lowercased()
        if same { question = .problem("Please choose another name", "This is the original video. It would be overwritten."); return }
        work("Saving the video", back: state, problem: "The video could not be saved") { f, report in
            let fm = FileManager.default
            let own = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            let tmp = (own ?? fm.temporaryDirectory).appendingPathComponent(UUID().uuidString + ".mp4")
            defer {
                try? fm.removeItem(at: tmp)
                if let o = own { try? fm.removeItem(at: o) }
            }
            try export(url, to: tmp, track: t, cancel: f) { report("Saving the video", $0) }
            if f.isSet { throw Cancelled() }
            try Job.put(tmp, at: target)
            return { self.saved = target; self.savedID = t.id; self.state = .done(target) }
        }
    }
    private static func put(_ file: URL, at target: URL) throws {
        if rename(file.path, target.path) == 0 { return }
        // other disk: copy next to the target first
        let fm = FileManager.default
        let near = target.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".mp4")
        defer { try? fm.removeItem(at: near) }
        try fm.copyItem(at: file, to: near)
        if rename(near.path, target.path) != 0 { throw AppError(String(cString: strerror(errno))) }
    }
    func backToReview() {
        guard case .done = state else { return }
        review()
    }
}
