// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

import AVFoundation
import AppKit
import CoreImage
import Vision

struct AppError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// Upright, constant frame rate, SDR. Also returns the frame rate.
func uprightComposition(_ asset: AVAsset) throws -> (AVMutableVideoComposition, Double) {
    guard let track = asset.tracks(withMediaType: .video).first else { throw AppError("This file has no video track.") }
    let comp = AVMutableVideoComposition(propertiesOf: asset)
    comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    let rate = Double(track.nominalFrameRate)
    let fps = rate > 1 ? min(rate, 60) : 30
    comp.frameDuration = CMTime(seconds: 1 / fps, preferredTimescale: 90000)
    return (comp, fps)
}

final class FrameReader {
    let width: Int, height: Int, fps: Double, estimatedFrames: Int
    private let reader: AVAssetReader
    private let output: AVAssetReaderVideoCompositionOutput

    init(_ asset: AVAsset) throws {
        let tracks = asset.tracks(withMediaType: .video)
        let (comp, rate) = try uprightComposition(asset)
        fps = rate
        width = Int(comp.renderSize.width); height = Int(comp.renderSize.height)
        estimatedFrames = max(1, Int(asset.duration.seconds * fps))
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderVideoCompositionOutput(
            videoTracks: tracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)])
        output.videoComposition = comp
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AppError("This video format cannot be read.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AppError("The video cannot be read.") }
    }
    func next() throws -> (CVPixelBuffer, CMTime)? {
        while let s = output.copyNextSampleBuffer() {
            if let b = CMSampleBufferGetImageBuffer(s) { return (b, CMSampleBufferGetPresentationTimeStamp(s)) }
        }
        if reader.status == .failed { throw reader.error ?? AppError("Reading the video failed.") }
        return nil
    }
    func cancel() { reader.cancelReading() }
}

func withPixels<T>(_ b: CVPixelBuffer, _ f: (UnsafeMutablePointer<UInt8>, Int, Int, Int) -> T) -> T {
    CVPixelBufferLockBaseAddress(b, [])
    defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    return f(p, CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b), CVPixelBufferGetBytesPerRow(b))
}

func visionCandidates(_ g: Gray) -> [Quad] {
    guard let ctx = CGContext(data: nil, width: g.w, height: g.h, bitsPerComponent: 8, bytesPerRow: g.w,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let mem = ctx.data else { return [] }
    let p = mem.assumingMemoryBound(to: UInt8.self)
    for i in 0..<(g.w * g.h) { p[i] = UInt8(max(0, min(255, g.d[i]))) }
    guard let img = ctx.makeImage() else { return [] }
    let req = VNDetectRectanglesRequest()
    req.maximumObservations = 12
    req.minimumSize = 0.25
    req.minimumAspectRatio = 0.3
    req.maximumAspectRatio = 1
    req.quadratureTolerance = 35
    req.minimumConfidence = 0.3
    try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
    let found: [VNRectangleObservation] = req.results ?? []
    return found.map { o in
        let c: [CGPoint] = [o.topLeft, o.topRight, o.bottomRight, o.bottomLeft]
        return Quad.ordered(c.map { Pt(x: Double($0.x) * Double(g.w) - 0.5, y: (1 - Double($0.y)) * Double(g.h) - 0.5) })
    }
}

func detectScreen(_ g: Gray) -> Found? { bestScreen(g, visionCandidates(g) + brightCandidates(g)) }

final class CancelFlag {
    private let lock = NSLock()
    private var v = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
}
struct Cancelled: Error {}

struct TrackResult {
    let id = UUID()
    var quads: [Quad], bend: Bend, trim: Double, focal: Double?, tracked: Double
    var times: [CMTime]
    func index(at s: Double) -> Int {
        var lo = 0, hi = times.count - 1
        while lo < hi {
            let m = (lo + hi) / 2
            if times[m].seconds < s { lo = m + 1 } else { hi = m }
        }
        return lo > 0 && s - times[lo - 1].seconds < times[lo].seconds - s ? lo - 1 : lo
    }
}

func outputSize(_ t: TrackResult, _ comp: AVVideoComposition) -> (Int, Int) {
    let w = Int(comp.renderSize.width), h = Int(comp.renderSize.height)
    return outputSize(t.quads, aspect: estimateAspect(t.quads, w: w, h: h, focal: t.focal))
}

/// Follows the screen at reduced size, then measures at full resolution. `seed`: corners in the first frame, in full resolution pixels.
func trackScreen(_ url: URL, seed: Quad?, cancel: CancelFlag, progress: (Double) -> Void) throws -> TrackResult? {
    func readAll(_ r: FrameReader, _ from: Double, _ to: Double, _ use: (CVPixelBuffer, CMTime) -> Void) throws {
        var n = 0
        while try autoreleasepool(invoking: { () throws -> Bool in
            if cancel.isSet { r.cancel(); throw Cancelled() }
            guard let (b, time) = try r.next() else { return false }
            use(b, time)
            n += 1
            progress(from + (to - from) * min(1, Double(n) / Double(r.estimatedFrames)))
            return true
        }) {}
    }
    let r = try FrameReader(AVURLAsset(url: url))
    let (gw, gh) = Gray.analysisSize(r.width, r.height)
    let kx = Double(gw) / Double(r.width), ky = Double(gh) / Double(r.height)
    let t = ScreenTracker(seed: seed?.scaled(kx, ky), detect: detectScreen)
    var times: [CMTime] = []
    try readAll(r, 0, 0.6) { b, time in
        t.add(withPixels(b) { p, w, h, s in Gray.fromBGRA(p, w, h, s) })
        times.append(time)
    }
    guard let coarse = t.finish() else { return nil }

    let edges = EdgeRefiner(guess: coarse.map { $0.scaled(1 / kx, 1 / ky) }, w: r.width, h: r.height)
    try readAll(try FrameReader(AVURLAsset(url: url)), 0.6, 1) { b, _ in
        withPixels(b) { p, w, h, s in edges.add(Frame(p: UnsafePointer(p), w: w, h: h, stride: s)) }
    }
    let e = edges.finish()
    let quads = seed.map { honour($0, e.quads, tol: max(1.5, 2.5 * Double(max(r.width, r.height)) / 1920)) } ?? e.quads
    return TrackResult(quads: quads, bend: e.bend, trim: e.trim, focal: e.model?.f,
                       tracked: Double(t.trackedFrames) / Double(max(1, t.frameCount)), times: times)
}

func firstFrame(_ url: URL) throws -> CGImage {
    let r = try FrameReader(AVURLAsset(url: url))
    defer { r.cancel() }
    guard let (b, _) = try r.next() else { throw AppError("The video has no frames.") }
    let ci = CIImage(cvPixelBuffer: b)
    guard let img = CIContext().createCGImage(ci, from: ci.extent) else { throw AppError("The first frame cannot be shown.") }
    return img
}

func outputURL(for src: URL, imported: Bool) -> URL {
    let fm = FileManager.default
    var dir = src.deletingLastPathComponent()
    if imported || !fm.isWritableFile(atPath: dir.path) {
        dir = fm.urls(for: .moviesDirectory, in: .userDomainMask)[0]
    }
    let base = src.deletingPathExtension().lastPathComponent + " flat"
    var u = dir.appendingPathComponent(base + ".mp4"), n = 2
    while fm.fileExists(atPath: u.path) { u = dir.appendingPathComponent("\(base) \(n).mp4"); n += 1 }
    return u
}

func export(_ url: URL, to out: URL, track: TrackResult, cancel: CancelFlag, progress: (Double) -> Void) throws {
    let asset = AVURLAsset(url: url), quads = track.quads
    let frames = try FrameReader(asset)
    let (W, H) = outputSize(quads, aspect: estimateAspect(quads, w: frames.width, h: frames.height, focal: track.focal))
    let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
    let color: [String: Any] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
    let rate = max(4_000_000, Int(Double(W * H) * frames.fps * 0.15))
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: W, AVVideoHeightKey: H,
        AVVideoColorPropertiesKey: color,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: rate] as [String: Any]])
    video.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H])
    writer.add(video)

    var audio: (AVAssetReader, AVAssetReaderTrackOutput, AVAssetWriterInput)?
    if let track = asset.tracks(withMediaType: .audio).first, let rd = try? AVAssetReader(asset: asset) {
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
        i.expectsMediaDataInRealTime = false
        if rd.canAdd(o), writer.canAdd(i) {
            rd.add(o)
            if rd.startReading() { writer.add(i); audio = (rd, o, i) }
        }
    }
    guard writer.startWriting() else { throw writer.error ?? AppError("The output file cannot be created.") }
    writer.startSession(atSourceTime: .zero)

    let stop = CancelFlag()   // ends the audio thread if the video fails
    let group = DispatchGroup()
    if let (_, o, i) = audio {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { i.markAsFinished(); group.leave() }
            while !stop.isSet, writer.status == .writing {
                if !i.isReadyForMoreMediaData { usleep(4000); continue }
                guard let s = o.copyNextSampleBuffer(), i.append(s) else { return }
            }
        }
    }
    do {
        var n = 0
        while try autoreleasepool(invoking: { () throws -> Bool in
            if cancel.isSet { throw Cancelled() }
            guard let (src, time) = try frames.next() else { return false }
            while !video.isReadyForMoreMediaData {
                if cancel.isSet { throw Cancelled() }
                if writer.status != .writing { throw writer.error ?? AppError("Writing the video failed.") }
                usleep(2000)
            }
            var made: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let dst = made
            else { throw writer.error ?? AppError("Out of video memory.") }
            let q = quads[min(n, quads.count - 1)]
            withPixels(src) { sp, sw, sh, ss in
                withPixels(dst) { dp, dw, dh, ds in warp(sp, sw, sh, ss, quad: q, bend: track.bend, trim: track.trim, dp, dw, dh, ds) }
            }
            guard adaptor.append(dst, withPresentationTime: time) else {
                throw writer.error ?? AppError("Writing the video failed.")
            }
            n += 1
            progress(min(1, Double(n) / Double(quads.count)))
            return true
        }) {}
        video.markAsFinished()
        group.wait()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? AppError("Finishing the file failed.") }
    } catch {
        stop.set()
        group.wait()
        frames.cancel()
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: out)
        throw error
    }
}
