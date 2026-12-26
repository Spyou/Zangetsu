import AVFoundation
import CryptoKit
import Flutter
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The user's own files for the Local tab: videos in Photos, and whatever is in
/// the folders they pick from Files. Downloads can go to a picked folder too.
/// Answers the same calls Android does, so the pages don't differ.
///
/// A video in Photos is `photos:<id>`. Everything else is a plain path.
final class LocalFilesBridge: NSObject, UIDocumentPickerDelegate {
  private static let photosPrefix = "photos:"
  private static let foldersKey = "localFolders"
  private static let maxDepth = 5
  private static let videoTypes: Set<String> = [
    "mp4", "mkv", "webm", "avi", "mov", "m4v", "ts", "m2ts", "flv", "3gp", "wmv", "mpg", "mpeg",
    "ogv",
  ]
  /// What AVFoundation can open, for lengths and pictures.
  private static let appleTypes: Set<String> = ["mp4", "mov", "m4v", "3gp"]

  private let scanning = DispatchQueue(label: "local-files", qos: .userInitiated)
  private let files = DispatchQueue(label: "local-files-read", qos: .userInitiated, attributes: .concurrent)
  /// Pictures decode a frame each, so only a few run at once.
  private let pictures: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 3
    queue.qualityOfService = .userInitiated
    return queue
  }()

  private var picking: FlutterResult?

  /// Folders opened this run, by the path they were picked at. Access lasts as
  /// long as the app does: a video can still be playing after its list closed.
  private var opened: [String: URL] = [:]
  private let openedLock = NSLock()

  /// A Photos file is only readable while its asset is alive. Main thread only.
  private var playing: [(uri: String, asset: AVAsset)] = []

  /// Name and size of a Photos video, slow to ask for. Only used on `scanning`.
  private var photoFacts: [String: (name: String, size: Int64)] = [:]
  /// Same for the length of a file, by path and date.
  private var lengths: [String: Int] = [:]

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "com.spyou.watch_app/device", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in self?.handle(call, result: result) }
    // Continue where the last run left off, without the Local tab being opened.
    scanning.async { [weak self] in
      for folder in Self.savedFolders { _ = try? self?.open(folder.path) }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let uri = args["uri"] as? String ?? ""
    let modified = (args["modified"] as? NSNumber)?.int64Value ?? 0
    func reply(_ value: Any?) { DispatchQueue.main.async { result(value) } }

    switch call.method {
    case "photosAccess":
      photosAccess(ask: args["ask"] as? Bool == true, reply)
    case "pickFolder":
      pickFolder(result)
    case "openFolder":
      let folder = args["path"] as? String ?? ""
      scanning.async { reply((try? self.open(folder))?.path) }
    case "localVideos":
      let folder = args["folder"] as? String
      scanning.async { reply(self.photoVideos() + self.folderVideos(folder)) }
    case "localVideoThumbnail":
      if uri.hasPrefix(Self.photosPrefix) {
        photoThumbnail(uri, modified: modified, reply)
      } else {
        pictures.addOperation { reply(self.fileThumbnail(uri, modified: modified)) }
      }
    case "playableVideo":
      if uri.hasPrefix(Self.photosPrefix) {
        playablePhoto(uri, reply)
      } else {
        files.async {
          reply(self.reading(uri) { $0.path } ?? Self.error("unreadable", "Can't read this video"))
        }
      }
    case "deleteVideos":
      deleteVideos(
        args["uris"] as? [String] ?? [], confirmed: args["confirmed"] as? Bool == true, reply)
    case "scanTree":
      let folder = args["treeUri"] as? String ?? ""
      scanning.async {
        do {
          let root = try self.open(Self.path(of: folder))
          reply(try self.scan(root).map {
            ["uri": $0.url.path, "path": $0.path, "size": $0.size, "modified": $0.modified]
              as [String: Any]
          })
        } catch {
          reply(Self.error("scan_failed", error.localizedDescription))
        }
      }
    case "copyDocument":
      let to = URL(fileURLWithPath: args["destPath"] as? String ?? "")
      files.async {
        let copied = self.reading(uri) { from -> Bool in
          try? FileManager.default.removeItem(at: to)
          try FileManager.default.copyItem(at: from, to: to)
          return true
        }
        reply(copied ?? false)
      }
    case "deleteDocuments":
      let paths = args["uris"] as? [String] ?? []
      files.async { reply(self.delete(paths)) }
    case "bookCover":
      let bytes = (args["bytes"] as? FlutterStandardTypedData)?.data
      let archive = args["archive"] as? Bool == true
      pictures.addOperation {
        reply(self.bookCover(uri, archive: archive, bytes: bytes, modified: modified))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func error(_ code: String, _ message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  private static func path(of folder: String) -> String {
    folder.hasPrefix("file:") ? URL(string: folder)?.path ?? folder : folder
  }

  // MARK: folders

  /// iOS only lets a picked folder be opened again through its bookmark.
  private static var savedFolders: [(path: String, bookmark: Data)] {
    let saved = UserDefaults.standard.array(forKey: foldersKey) as? [[String: Any]] ?? []
    return saved.compactMap {
      guard let path = $0["path"] as? String, let bookmark = $0["bookmark"] as? Data else { return nil }
      return (path, bookmark)
    }
  }

  private static func save(_ bookmark: Data, for path: String) {
    // Older ones are kept: earlier downloads may still be in them.
    let kept = savedFolders.filter { $0.path != path }.suffix(31) + [(path, bookmark)]
    UserDefaults.standard.set(
      kept.map { ["path": $0.0, "bookmark": $0.1] as [String: Any] }, forKey: foldersKey)
  }

  private func open(_ path: String) throws -> URL {
    openedLock.lock()
    defer { openedLock.unlock() }
    if let url = opened[path] { return url }
    guard let bookmark = Self.savedFolders.first(where: { $0.path == path })?.bookmark else {
      throw CocoaError(.fileReadNoPermission)
    }
    var stale = false
    let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
    // A bookmark follows a deleted folder into Recently Deleted.
    if url.path.contains("/.Trash/") { throw CocoaError(.fileNoSuchFile) }
    _ = url.startAccessingSecurityScopedResource()
    opened[path] = url
    if stale || url.path != path, let fresh = try? url.bookmarkData() {
      Self.save(fresh, for: path)
      // Moved or renamed: it can be asked for by its new path from now on.
      Self.save(fresh, for: url.path)
      opened[url.path] = url
    }
    return url
  }

  private func pickFolder(_ result: @escaping FlutterResult) {
    guard picking == nil, let presenter = Self.topController else { return result(nil) }
    picking = result
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    picker.delegate = self
    presenter.present(picker, animated: true)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    picking?(nil)
    picking = nil
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    let result = picking
    picking = nil
    guard let url = urls.first else { result?(nil); return }
    let access = url.startAccessingSecurityScopedResource()
    do {
      Self.save(try url.bookmarkData(), for: url.path)
      openedLock.lock()
      opened[url.path] = url
      openedLock.unlock()
      result?(url.absoluteString)
    } catch {
      if access { url.stopAccessingSecurityScopedResource() }
      result?(Self.error("pick_failed", error.localizedDescription))
    }
  }

  private static var topController: UIViewController? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
  }

  private struct Found {
    let url: URL
    /// Inside the folder.
    let path: String
    let size: Int64
    /// Milliseconds, as Android gives.
    let modified: Int64
  }

  private func scan(_ root: URL) throws -> [Found] {
    guard try root.checkResourceIsReachable(),
      let all = FileManager.default.enumerator(atPath: root.path)
    else { throw CocoaError(.fileReadNoSuchFile) }
    var out: [Found] = []
    while var path = all.nextObject() as? String {
      let attributes = all.fileAttributes
      if attributes?[.type] as? FileAttributeType == .typeDirectory {
        if all.level >= Self.maxDepth { all.skipDescendants() }
        continue
      }
      // "Book.epub" still in iCloud is listed as ".Book.epub.icloud".
      let name = (path as NSString).lastPathComponent
      if name.hasPrefix("."), name.hasSuffix(".icloud") {
        path = (path as NSString).deletingLastPathComponent + "/" + name.dropFirst().dropLast(7)
        if path.hasPrefix("/") { path.removeFirst() }
      }
      let date = attributes?[.modificationDate] as? Date
      out.append(
        Found(
          url: root.appendingPathComponent(path), path: path,
          size: (attributes?[.size] as? NSNumber)?.int64Value ?? 0,
          modified: Int64((date?.timeIntervalSince1970 ?? 0) * 1000)))
    }
    return out
  }

  /// Runs [body] once the file is here, fetching it from iCloud if need be.
  private func reading<T>(_ path: String, _ body: (URL) throws -> T) -> T? {
    var failed: NSError?
    var out: T?
    NSFileCoordinator().coordinate(
      readingItemAt: URL(fileURLWithPath: path), options: .withoutChanges, error: &failed
    ) { url in
      guard FileManager.default.isReadableFile(atPath: url.path) else { return }
      out = try? body(url)
    }
    return failed == nil ? out : nil
  }

  /// False for a file that would first have to come from iCloud.
  private static func isHere(_ path: String) -> Bool {
    let url = URL(fileURLWithPath: path)
    let values = try? url.resourceValues(forKeys: [
      .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
    ])
    if values?.isUbiquitousItem == true {
      return values?.ubiquitousItemDownloadingStatus != .notDownloaded
    }
    return FileManager.default.isReadableFile(atPath: path)
  }

  /// Deletes files, and the folders inside a picked one that are left empty.
  private func delete(_ paths: [String]) -> Bool {
    openedLock.lock()
    let roots = opened.values.map(\.path)
    openedLock.unlock()
    var gone = 0
    for path in paths {
      let url = URL(fileURLWithPath: path)
      var failed: NSError?
      var removed = false
      NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &failed) {
        removed = (try? FileManager.default.removeItem(at: $0)) != nil
      }
      guard removed else { continue }
      gone += 1
      var folder = url.deletingLastPathComponent()
      while roots.contains(where: { folder.path.hasPrefix($0 + "/") }), !roots.contains(folder.path),
        let left = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
        left.allSatisfy({ $0 == ".DS_Store" }),
        (try? FileManager.default.removeItem(at: folder)) != nil
      {
        folder.deleteLastPathComponent()
      }
    }
    return gone == paths.count
  }

  private func folderVideos(_ folder: String?) -> [[String: Any]] {
    guard let folder, let root = try? open(Self.path(of: folder)), let found = try? scan(root)
    else { return [] }
    // The top of a place in Files has a name only iOS itself uses.
    let title: String
    switch root.lastPathComponent {
    case "File Provider Storage": title = "On My iPhone"
    case "com~apple~CloudDocs": title = "iCloud Drive"
    default: title = root.lastPathComponent
    }
    return found.compactMap { file in
      let type = file.url.pathExtension.lowercased()
      guard Self.videoTypes.contains(type),
        !file.path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
      else { return nil }
      var length = 0
      if Self.appleTypes.contains(type) {
        let key = "\(file.url.path)|\(file.modified)"
        if let known = lengths[key] {
          length = known
        } else if Self.isHere(file.url.path) {
          let seconds = AVURLAsset(url: file.url).duration.seconds
          length = seconds.isFinite ? Int(seconds * 1000) : 0
          lengths[key] = length
        }
      }
      return [
        "uri": file.url.path, "path": "\(title)/\(file.path)", "size": file.size,
        "durationMs": length, "modified": file.modified / 1000,
      ]
    }
  }

  // MARK: Photos

  private func photosAccess(ask: Bool, _ reply: @escaping (Any?) -> Void) {
    func name(_ status: PHAuthorizationStatus) -> String {
      switch status {
      case .authorized: return "all"
      case .limited: return "some"
      default: return "none"
      }
    }
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard ask else { return reply(name(status)) }
    if status == .notDetermined {
      PHPhotoLibrary.requestAuthorization(for: .readWrite) { reply(name($0)) }
      return
    }
    // iOS asks once. After that only its settings can change the answer.
    if status != .authorized, let settings = URL(string: UIApplication.openSettingsURLString) {
      UIApplication.shared.open(settings)
    }
    reply(name(status))
  }

  private func photoVideos() -> [[String: Any]] {
    guard [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    else { return [] }
    var out: [[String: Any]] = []
    PHAsset.fetchAssets(with: .video, options: nil).enumerateObjects { asset, _, _ in
      let id = asset.localIdentifier
      if self.photoFacts[id] == nil {
        let resources = PHAssetResource.assetResources(for: asset)
        let file = resources.first { $0.type == .video } ?? resources.first
        self.photoFacts[id] = (
          (file?.originalFilename ?? "Video").replacingOccurrences(of: "/", with: "-"),
          (file?.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
        )
      }
      let facts = self.photoFacts[id]!
      out.append([
        "uri": Self.photosPrefix + id, "path": "Photos/\(facts.name)", "size": facts.size,
        "durationMs": Int(asset.duration * 1000),
        "modified": Int((asset.creationDate ?? asset.modificationDate ?? .distantPast)
          .timeIntervalSince1970),
      ])
    }
    return out
  }

  private func asset(_ uri: String) -> PHAsset? {
    let id = String(uri.dropFirst(Self.photosPrefix.count))
    return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
  }

  private func playablePhoto(_ uri: String, _ reply: @escaping (Any?) -> Void) {
    let missing = Self.error("unreadable", "Can't read this video")
    guard let asset = asset(uri) else { return reply(missing) }
    let options = PHVideoRequestOptions()
    options.isNetworkAccessAllowed = true
    options.version = .original
    options.deliveryMode = .highQualityFormat
    PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { found, _, _ in
      if let file = found as? AVURLAsset,
        let handle = FileHandle(forReadingAtPath: file.url.path)
      {
        try? handle.close()
        DispatchQueue.main.async {
          // The one playing, and the next one fetched early.
          self.playing = self.playing.filter { $0.uri != uri }.suffix(2) + [(uri, file)]
          reply(file.url.path)
        }
        return
      }
      // Photos won't hand over the file itself, so play a copy.
      guard
        let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .video })
      else { return reply(missing) }
      let out = Self.cached("local_playing", uri, resource.originalFilename)
      if FileManager.default.fileExists(atPath: out.path) { return reply(out.path) }
      Self.trim(out.deletingLastPathComponent(), keep: 1)
      let part = out.appendingPathExtension("part")
      try? FileManager.default.removeItem(at: part)
      let network = PHAssetResourceRequestOptions()
      network.isNetworkAccessAllowed = true
      PHAssetResourceManager.default().writeData(for: resource, toFile: part, options: network) {
        guard $0 == nil, (try? FileManager.default.moveItem(at: part, to: out)) != nil else {
          try? FileManager.default.removeItem(at: part)
          return reply(missing)
        }
        reply(out.path)
      }
    }
  }

  private func photoThumbnail(
    _ uri: String, modified: Int64, _ reply: @escaping (Any?) -> Void
  ) {
    pictures.addOperation {
      let out = Self.cached("local_thumbs", "\(uri)|\(modified)", "a.jpg")
      if FileManager.default.fileExists(atPath: out.path) { return reply(out.path) }
      guard let asset = self.asset(uri) else { return reply(nil) }
      let options = PHImageRequestOptions()
      options.isSynchronous = true
      options.isNetworkAccessAllowed = true
      options.deliveryMode = .highQualityFormat
      options.resizeMode = .fast
      var image: UIImage?
      PHImageManager.default().requestImage(
        for: asset, targetSize: CGSize(width: 384, height: 384), contentMode: .aspectFill,
        options: options
      ) { found, _ in image = found }
      reply(Self.write(image, to: out))
    }
  }

  private func fileThumbnail(_ path: String, modified: Int64) -> String? {
    let out = Self.cached("local_thumbs", "\(path)|\(modified)", "a.jpg")
    if FileManager.default.fileExists(atPath: out.path) { return out.path }
    let url = URL(fileURLWithPath: path)
    guard Self.appleTypes.contains(url.pathExtension.lowercased()), Self.isHere(path) else {
      return nil
    }
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 384, height: 384)
    // The very first frame is often black.
    let at = CMTime(seconds: min(10, asset.duration.seconds / 4), preferredTimescale: 600)
    guard let frame = try? generator.copyCGImage(at: at.isNumeric ? at : .zero, actualTime: nil)
    else { return nil }
    return Self.write(UIImage(cgImage: frame), to: out)
  }

  // MARK: deleting videos

  /// Photos asks the user itself. For files this answers nil until `confirmed`,
  /// so the app asks instead.
  private func deleteVideos(
    _ uris: [String], confirmed: Bool, _ reply: @escaping (Any?) -> Void
  ) {
    let paths = uris.filter { !$0.hasPrefix(Self.photosPrefix) }
    if !paths.isEmpty && !confirmed { return reply(nil) }
    let failed = Self.error("delete_failed", "Couldn't delete")
    files.async {
      if !paths.isEmpty && !self.delete(paths) { return reply(failed) }
      let ids = uris.filter { $0.hasPrefix(Self.photosPrefix) }
        .map { String($0.dropFirst(Self.photosPrefix.count)) }
      if ids.isEmpty { return reply(true) }
      PHPhotoLibrary.shared().performChanges {
        PHAssetChangeRequest.deleteAssets(
          PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
      } completionHandler: { done, error in
        let refused = (error as? PHPhotosError)?.code == .userCancelled
        reply(done || refused ? done : failed)
      }
    }
  }

  // MARK: pictures

  /// Path of a small cover. For an archive the app reads the picture out of it
  /// and sends it as [bytes]; nil means it should.
  private func bookCover(_ uri: String, archive: Bool, bytes: Data?, modified: Int64) -> Any? {
    let out = Self.cached("local_covers", "\(uri)|\(modified)", "a.jpg")
    if FileManager.default.fileExists(atPath: out.path) { return out.path }
    if bytes == nil && !Self.isHere(uri) { return Self.error("in_icloud", "Not on this phone") }
    if bytes == nil && archive { return nil }
    guard let data = bytes ?? (try? Data(contentsOf: URL(fileURLWithPath: uri))),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let small = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 480,
        ] as CFDictionary)
    else { return nil }
    return Self.write(UIImage(cgImage: small), to: out)
  }

  private static func cached(_ folder: String, _ key: String, _ name: String) -> URL {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(folder)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let hash = Insecure.SHA1.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    return dir.appendingPathComponent(hash)
      .appendingPathExtension((name as NSString).pathExtension)
  }

  private static func write(_ image: UIImage?, to url: URL) -> String? {
    guard let data = image?.jpegData(compressionQuality: 0.8),
      (try? data.write(to: url, options: .atomic)) != nil
    else { return nil }
    return url.path
  }

  /// Leaves the [keep] newest files.
  private static func trim(_ dir: URL, keep: Int) {
    let all = (try? FileManager.default.contentsOfDirectory(
      at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    func date(_ url: URL) -> Date {
      (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        ?? .distantPast
    }
    for old in all.sorted(by: { date($0) > date($1) }).dropFirst(keep) {
      try? FileManager.default.removeItem(at: old)
    }
  }
}
