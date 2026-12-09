import AVFoundation
import Flutter
import UIKit

/// Scrub-preview frames on iOS: URL + time in, JPEG bytes out. Answers the same two
/// channels Android does ("zangetsu/seek_preview" for files, "zangetsu/keyframe_thumbs"
/// for streams), both through AVAssetImageGenerator. It only reads formats AVFoundation
/// knows (mp4, mov, HLS); anything else (mkv, ...) returns nil and the player shows the
/// plain time bubble instead.
final class SeekPreviewBridge {
  private let queue = DispatchQueue(label: "seek-preview", qos: .userInitiated)
  private var generators: [String: AVAssetImageGenerator] = [:]

  /// Streams (HLS) can't go through AVAssetImageGenerator, so one muted, paused player
  /// per stream seeks and hands back the frame through a video output. Main thread only.
  private struct Stream {
    let url: String
    let player: AVPlayer
    let output: AVPlayerItemVideoOutput
  }
  private var stream: Stream?
  private let ciContext = CIContext()

  init(messenger: FlutterBinaryMessenger) {
    for name in ["zangetsu/seek_preview", "zangetsu/keyframe_thumbs"] {
      FlutterMethodChannel(name: name, binaryMessenger: messenger)
        .setMethodCallHandler { [weak self] call, result in self?.handle(call, result: result) }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "frame":
      guard let a = call.arguments as? [String: Any], let url = a["url"] as? String else {
        NSLog("[seekpreview-ios] bad args: \(String(describing: call.arguments))")
        result(nil)
        return
      }
      let ms = (a["positionMs"] as? NSNumber)?.int64Value ?? 0
      let headers = a["headers"] as? [String: String]
      let maxWidth = (a["maxWidth"] as? NSNumber)?.doubleValue ?? 320
      if url.hasPrefix("http") {
        streamFrame(url: url, ms: ms, headers: headers, maxWidth: maxWidth) { data in
          result(data.map { FlutterStandardTypedData(bytes: $0) })
        }
        return
      }
      queue.async {
        let data = self.frame(url: url, ms: ms, headers: headers, maxWidth: maxWidth)
        DispatchQueue.main.async { result(data.map { FlutterStandardTypedData(bytes: $0) }) }
      }
    case "release":
      queue.async {
        self.generators.removeAll()
        DispatchQueue.main.async {
          self.stream = nil
          result(nil)
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// One generator per URL, so a drag over the same video reuses the opened asset.
  private func generator(url: String, headers: [String: String]?) -> AVAssetImageGenerator? {
    if let g = generators[url] { return g }
    let target = url.hasPrefix("/") ? URL(fileURLWithPath: url) : URL(string: url)
    guard let target else { return nil }
    var options: [String: Any]? = nil
    if let headers, !headers.isEmpty { options = ["AVURLAssetHTTPHeaderFieldsKey": headers] }
    let g = AVAssetImageGenerator(asset: AVURLAsset(url: target, options: options))
    g.appliesPreferredTrackTransform = true
    // Any nearby keyframe will do for a thumbnail; exact frames would mean decoding more.
    let slack = CMTime(seconds: 2, preferredTimescale: 600)
    g.requestedTimeToleranceBefore = slack
    g.requestedTimeToleranceAfter = slack
    generators[url] = g
    return g
  }

  private func frame(url: String, ms: Int64, headers: [String: String]?, maxWidth: Double) -> Data? {
    guard let g = generator(url: url, headers: headers) else {
      NSLog("[seekpreview-ios] no generator for \(url)")
      return nil
    }
    g.maximumSize = CGSize(width: maxWidth, height: maxWidth)
    let time = CMTime(value: ms, timescale: 1000)
    let image: CGImage
    do { image = try g.copyCGImage(at: time, actualTime: nil) } catch {
      NSLog("[seekpreview-ios] frame failed: \(error)")
      return nil
    }
    let jpg = UIImage(cgImage: image).jpegData(compressionQuality: 0.7)
    return jpg
  }

  // MARK: streams

  private func streamFrame(
    url: String, ms: Int64, headers: [String: String]?, maxWidth: Double,
    done: @escaping (Data?) -> Void
  ) {
    guard let target = URL(string: url) else { return done(nil) }
    if stream?.url != url {
      var options: [String: Any]? = nil
      if let headers, !headers.isEmpty { options = ["AVURLAssetHTTPHeaderFieldsKey": headers] }
      let item = AVPlayerItem(asset: AVURLAsset(url: target, options: options))
      let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      ])
      item.add(output)
      let player = AVPlayer(playerItem: item)
      player.isMuted = true
      player.automaticallyWaitsToMinimizeStalling = false
      stream = Stream(url: url, player: player, output: output)
    }
    guard let s = stream else { return done(nil) }

    var finished = false
    let finish: (Data?) -> Void = { data in
      if finished { return }
      finished = true
      s.player.pause()
      done(data)
    }
    // A stream that never answers must not hold up the next request.
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { finish(nil) }

    let slack = CMTime(seconds: 2, preferredTimescale: 600)
    s.player.seek(to: CMTime(value: ms, timescale: 1000), toleranceBefore: slack, toleranceAfter: slack) {
      [weak self] ok in
      guard ok, let self else { return finish(nil) }
      self.pollFrame(s, attempt: 0, maxWidth: maxWidth, finish: finish)
    }
  }

  private func pollFrame(_ s: Stream, attempt: Int, maxWidth: Double, finish: @escaping (Data?) -> Void) {
    let time = s.player.currentTime()
    if let buffer = s.output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
      let image = CIImage(cvPixelBuffer: buffer)
      let scale = min(1, maxWidth / image.extent.width)
      let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
      let data = ciContext.jpegRepresentation(
        of: small, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.7])
      return finish(data)
    }
    guard attempt < 50 else { return finish(nil) }
    // A paused player sometimes shows nothing until it has played a moment.
    if attempt == 8, s.player.rate == 0 { s.player.play() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
      self?.pollFrame(s, attempt: attempt + 1, maxWidth: maxWidth, finish: finish)
    }
  }
}
