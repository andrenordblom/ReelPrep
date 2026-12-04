import AVFoundation
import CoreImage
import Foundation

/// Writes a video's frames in reverse order to a new file: for reversed cuts in the preview (the whole preview
/// copy, once) and in the rendered video (just the cut's part of the original). AVFoundation can't play a track
/// backwards in a composition, so the frames are read in short chunks from the end and written last first.
/// The output is upright (the file's rotation applied), scaled to fit `maxSide`, SDR Rec. 709, H.264, no sound.
public enum Reverser {
    public enum ReverseError: Error, CustomStringConvertible {
        case noVideo(String), failed(String)
        public var description: String {
            switch self {
            case .noVideo(let n): return "\(n) has no video track."
            case .failed(let m): return "Reversing failed: \(m)"
            }
        }
    }

    /// Reverses `range` of `url` (file time from 0; nil = the whole video) into `out` (a .mov), at the video's
    /// frame rate. Frame k of the output is the k-th frame from the end of the range.
    public static func reverse(_ url: URL, range: CMTimeRange? = nil, maxSide: CGFloat, bitRate: Int, to out: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ReverseError.noVideo(url.lastPathComponent)
        }
        let (natural, preferred, minFD, trackRange) = try await track.load(.naturalSize, .preferredTransform,
                                                                           .minFrameDuration, .timeRange)
        let upright = CGRect(origin: .zero, size: natural).applying(preferred)
        let scale = min(1, maxSide / max(abs(upright.width), abs(upright.height)))
        func even(_ v: CGFloat) -> Int { max(2, Int((v * scale / 2).rounded()) * 2) }
        let outW = even(abs(upright.width)), outH = even(abs(upright.height))
        let fd = minFD.isValid && minFD.seconds > 0 ? minFD : CMTime(value: 1, timescale: 30)
        let full = range ?? CMTimeRange(start: .zero, duration: trackRange.duration)

        try? FileManager.default.removeItem(at: out)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mov)
        let colour: [String: Any] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                     AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                     AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: outW, AVVideoHeightKey: outH,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate],
            AVVideoColorPropertiesKey: colour,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outW, kCVPixelBufferHeightKey as String: outH,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw ReverseError.failed(writer.error?.localizedDescription ?? "can't write") }
        writer.startSession(atSourceTime: .zero)

        // Upright and scaled, as the reader hands the frames over.
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: outW, height: outH)
        composition.frameDuration = fd
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: trackRange.end)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let s = CGFloat(outW) / abs(upright.width)
        layer.setTransform(preferred.concatenating(CGAffineTransform(translationX: -upright.minX, y: -upright.minY))
                               .concatenating(CGAffineTransform(scaleX: s, y: s)), at: .zero)
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]

        let context = CIContext()
        let chunk = CMTime(value: 1, timescale: 2)   // half a second at a time: at most ~30 frames held
        var upper = full.end
        var written: Int64 = 0
        while upper > full.start {
            let lower = CMTimeMaximum(full.start, upper - chunk)
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: lower, end: upper)
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            output.videoComposition = composition
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw ReverseError.failed("can't read \(url.lastPathComponent)") }
            reader.add(output)
            guard reader.startReading() else {
                throw ReverseError.failed(reader.error?.localizedDescription ?? "can't read \(url.lastPathComponent)")
            }
            // This chunk's frames, copied out of the reader's buffers (so it can keep decoding).
            var frames: [CVPixelBuffer] = []
            while let sample = output.copyNextSampleBuffer() {
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                guard pts >= lower, pts < upper, let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                guard let pool = adaptor.pixelBufferPool else { throw ReverseError.failed("no buffer pool") }
                var copy: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &copy)
                guard let copy else { throw ReverseError.failed("out of buffers") }
                context.render(CIImage(cvPixelBuffer: buffer), to: copy)
                frames.append(copy)
            }
            if reader.status == .failed { throw ReverseError.failed(reader.error?.localizedDescription ?? "read error") }
            for f in frames.reversed() {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                guard adaptor.append(f, withPresentationTime: CMTimeMultiply(fd, multiplier: Int32(written))) else {
                    throw ReverseError.failed(writer.error?.localizedDescription ?? "can't append a frame")
                }
                written += 1
            }
            upper = lower
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw ReverseError.failed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }
    }
}

public extension Proxies {
    /// The preview copy played backwards (whole clip), made once and kept next to the preview copy.
    /// Reversed proxy time r shows the clip at time (clip duration − r).
    static func reversedURL(for clip: URL, folder: URL = Proxies.folder) -> URL {
        let p = url(for: clip, folder: folder)
        return p.deletingPathExtension().appendingPathExtension("reversed.mov")
    }

    static func makeReversed(for clip: URL, folder: URL = Proxies.folder) async throws -> URL {
        let out = reversedURL(for: clip, folder: folder)
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let proxy = try await make(for: clip, folder: folder)
        let tmp = out.deletingPathExtension().deletingPathExtension().appendingPathExtension("part.mov")
        try await Reverser.reverse(proxy, maxSide: 960, bitRate: 4_000_000, to: tmp)
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: tmp, to: out)
        return out
    }
}
