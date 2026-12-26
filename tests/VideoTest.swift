// Copyright (C) 2026 Mark Ambrus
// SPDX-License-Identifier: GPL-3.0-only

// Sends the simulated clip through the app code as a real video with sound. Needs macOS.
import AVFoundation

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("unfilm-\(UUID().uuidString)")
let source = folder.appendingPathComponent("clip.mov"), target = folder.appendingPathComponent("clip flat.mp4")

func tone(_ seconds: Double) throws -> CMSampleBuffer {
    let count = Int(seconds * 48000), bytes = count * 2
    let wave = (0..<count).map { Int16(9000 * sin(Double($0) * 2 * .pi * 440 / 48000)) }
    var sound = AudioStreamBasicDescription(
        mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?, block: CMBlockBuffer?, sample: CMSampleBuffer?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &sound, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                       customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                       flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    guard let f = format, let b = block else { throw AppError("no sound") }
    _ = wave.withUnsafeBytes {
        CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: b, offsetIntoDestination: 0, dataLength: bytes)
    }
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: b, formatDescription: f, sampleCount: count,
        presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
    guard let s = sample else { throw AppError("no sound") }
    return s
}

func record() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let writer = try AVAssetWriter(outputURL: source, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000]])
    let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H])
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000])
    writer.add(video)
    writer.add(audio)
    guard writer.startWriting() else { throw writer.error ?? AppError("cannot write") }
    writer.startSession(atSourceTime: .zero)
    guard audio.append(try tone(Double(frames) / 30)) else { throw writer.error ?? AppError("cannot write the sound") }
    audio.markAsFinished()
    let picture = UnsafeMutablePointer<UInt8>.allocate(capacity: W * H * 4)
    defer { picture.deallocate() }
    for t in 0..<frames {
        film(t, picture)
        while !video.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? AppError("cannot write") }
            usleep(2000)
        }
        var made: CVPixelBuffer?
        guard let pool = pixels.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let b = made
        else { throw AppError("no memory") }
        withPixels(b) { p, _, h, stride in for y in 0..<h { memcpy(p + y * stride, picture + y * W * 4, W * 4) } }
        guard pixels.append(b, withPresentationTime: CMTime(value: Int64(t), timescale: 30)) else { throw writer.error ?? AppError("cannot write") }
    }
    video.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw writer.error ?? AppError("cannot finish") }
}

@main struct VideoTest {
    static func main() {
        print("A real video file")
        do {
            defer { try? FileManager.default.removeItem(at: folder) }
            try record()
            guard let track = try trackScreen(source, seed: nil, cancel: CancelFlag(), progress: { _ in }) else {
                check(false, "the screen is found")
                finish()
            }
            check(track.tracked > 0.99 && track.quads.count == frames, "the screen is found and followed in all \(frames) frames")
            let worst = zip(track.quads, 0..<frames).map { $0.maxDistance(trueCorners($1)) }.max() ?? 99
            check(worst < 3, "corners never more than 3 px off (\(px(worst)))")

            try export(source, to: target, track: track, cancel: CancelFlag(), progress: { _ in })
            let made = AVURLAsset(url: target)
            check(!made.tracks(withMediaType: .audio).isEmpty, "the sound is kept")
            check(abs(made.duration.seconds - Double(frames) / 30) < 0.1, String(format: "the length is kept (%.2f s)", made.duration.seconds))
            let reader = try FrameReader(made)
            let shape = Double(reader.width) / Double(reader.height)
            check(abs(shape - 1.6) < 0.02, String(format: "the shape of the screen is right (%d x %d, %.3f)", reader.width, reader.height, shape))
            var count = 0, off = 0.0, n = 0.0
            while let (b, _) = try reader.next() {
                withPixels(b) { p, w, h, stride in
                    for y in Swift.stride(from: 6, to: h - 6, by: 11) { for x in Swift.stride(from: 6, to: w - 6, by: 11) {
                        off += abs(Double(p[y * stride + x * 4]) - scene((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h), count)); n += 1
                    } }
                }
                count += 1
            }
            check(count == frames, "no frame is lost (\(count))")
            check(off / max(1, n) < 10, String(format: "the picture matches the original screen (average difference %.1f of 255)", off / max(1, n)))
        } catch {
            check(false, "no error (\(error.localizedDescription))")
        }
        print("A dark window that touches one side")
        let clip = (0..<24).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: W * H * 4) }
        for side in 0..<4 {
            darkSide = side
            for (t, p) in clip.enumerated() { film(t, p) }
            let worst = worstCorner(clip, detect: detectScreen)
            check(worst < 3, "\(sideNames[side]): corners never more than 3 px off (\(px(worst)))")
        }
        finish()
    }
}
