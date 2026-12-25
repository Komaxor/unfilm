// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import UniformTypeIdentifiers

@main
struct UnfilmApp: App {
    @StateObject private var job = Job()
    var body: some Scene {
        Window("Unfilm", id: "main") {
            ContentView(job: job)
                .frame(minWidth: 700, minHeight: 520)
                .onOpenURL { job.open($0) }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { ContentView(job: job).choose() }.keyboardShortcut("o").disabled(job.isBusy)
                Divider()
                Button("Save") { job.save() }.keyboardShortcut("s").disabled(!job.canSave)
                Button("Save as…") { ContentView(job: job).saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!job.isReviewing)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { job.undo() }.keyboardShortcut("z").disabled(!job.canUndo)
                Button("Redo") { job.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!job.canRedo)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var job: Job
    @State private var hover = false

    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(hover ? Color.accentColor.opacity(0.12) : Color.clear)
            .onDrop(of: [UTType.fileURL, UTType.movie], isTargeted: $hover) { accept($0) }
            .alert(job.question?.title ?? "", isPresented: asking, presenting: job.question) { q in
                answers(q)
            } message: { q in
                Text(q.message)
            }
    }

    @ViewBuilder private var content: some View {
        switch job.state {
        case .idle:
            dropArea("Drop a video of a screen here", "You can check the result and correct the corners before anything is saved.")
        case .working(let text, let value):
            VStack(spacing: 14) {
                Text(job.source?.lastPathComponent ?? "").foregroundColor(.secondary).lineLimit(1)
                Text(value > 0 ? "\(text), \(Int((value * 100).rounded()))%" : text).font(.headline)
                ProgressView(value: value).frame(width: 340)
                Button("Cancel") { job.cancel() }.keyboardShortcut(.cancelAction)
            }
        case .corners(let img):
            CornerScreen(job: job, image: img)
        case .review(let player):
            ReviewScreen(job: job, player: player) { saveAs() }
                .id(ObjectIdentifier(player))   // stops the old player
        case .done(let url):
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundColor(.green)
                VStack(spacing: 4) {
                    Text(url.lastPathComponent).font(.headline)
                    Text("Saved in the folder “\(url.deletingLastPathComponent().lastPathComponent)”")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Button("Play") { NSWorkspace.shared.open(url) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .keyboardShortcut(.defaultAction)
                }
                HStack {
                    Button("Back to the check") { job.backToReview() }.keyboardShortcut(.cancelAction)
                    Button("New video") { choose() }
                }
                Text("You can also drop the next video here.").foregroundColor(.secondary)
            }
        case .failed(let text):
            VStack(spacing: 14) {
                Text(text).foregroundColor(.red).multilineTextAlignment(.center)
                dropArea("Drop another video", "")
            }
        }
    }

    private func dropArea(_ text: String, _ detail: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.dashed.badge.record").font(.system(size: 44)).foregroundColor(.secondary)
            Text(text).font(.title3)
            Text(detail).foregroundColor(.secondary)
            Button("Choose video") { choose() }.keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [8])))
    }

    private var asking: Binding<Bool> {
        Binding(get: { job.question != nil }, set: { if !$0 { job.question = nil } })
    }
    @ViewBuilder private func answers(_ q: Job.Question) -> some View {
        switch q {
        case .discard:
            Button("Close without saving", role: .destructive) { job.reset() }
            Button("Keep", role: .cancel) {}
        case .open(let url, let imported):
            Button("Open without saving", role: .destructive) { job.begin(url, imported: imported) }
            Button("Keep", role: .cancel) {}
        case .replace(let url):
            Button("Replace") { job.write(to: url) }
            Button("Keep both") { if let u = job.defaultURL { job.write(to: u) } }
            Button("Cancel", role: .cancel) {}
        case .problem:
            Button("OK", role: .cancel) {}
        }
    }

    func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType.movie]
        if p.runModal() == .OK, let u = p.url { job.open(u) }
    }
    func saveAs() {
        guard job.isReviewing, let d = job.suggestedURL else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType.mpeg4Movie]
        p.directoryURL = d.deletingLastPathComponent()
        p.nameFieldStringValue = d.lastPathComponent
        if p.runModal() == .OK, let u = p.url { job.write(to: u) }
    }

    private func accept(_ items: [NSItemProvider]) -> Bool {
        guard !job.isBusy, let p = items.first else { return false }
        let job = self.job
        if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let u = url { DispatchQueue.main.async { job.open(u) } }
            }
            return true
        }
        // Photos hands over a temporary copy
        _ = p.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
            guard let u = url else { return }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let copy = dir.appendingPathComponent(u.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: u, to: copy)
                DispatchQueue.main.async { job.open(copy, imported: true) }
            } catch {
                let text = error.localizedDescription
                DispatchQueue.main.async { job.question = .problem("The video could not be opened", text) }
            }
        }
        return true
    }
}

struct HistoryButtons: View {
    @ObservedObject var job: Job
    let what: String
    var body: some View {
        HStack(spacing: 6) {
            Button { job.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut("z").disabled(!job.canUndo).help("Undo \(what) (⌘Z)")
            Button { job.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!job.canRedo).help("Redo \(what) (⇧⌘Z)")
        }
    }
}
