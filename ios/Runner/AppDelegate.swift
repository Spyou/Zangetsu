import Flutter
import UIKit
import ActivityKit
import zangetsu_ios_hls

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var mangayomiCloudflareBridge: MangayomiCloudflareBridge?
  private var phoneVoiceSearchBridge: PhoneVoiceSearchBridge?
  private var mpvPictureInPicture: AnyObject?
  private var discordPresenceBridge: DiscordPresenceBridge?
  private var seekPreviewBridge: SeekPreviewBridge?
  private var localFilesBridge: LocalFilesBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 16.2, *) {
      NotificationCenter.default.addObserver(
        self, selector: #selector(nativeDownloadActivity(_:)),
        name: Notification.Name("zangetsu.nativeDownloadActivity"), object: nil
      )
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    if ZangetsuIosHlsPlugin.handleBackgroundEvents(identifier, completion: completionHandler) {
      return
    }
    super.application(
      application,
      handleEventsForBackgroundURLSession: identifier,
      completionHandler: completionHandler
    )
  }

  @objc private func nativeDownloadActivity(_ notification: Notification) {
    guard #available(iOS 16.2, *), let data = notification.userInfo as? [String: Any] else { return }
    Task { @MainActor in
      DownloadActivityCoordinator.shared.receive(data, native: true)
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    if #available(iOS 16.0, *) {
      let textures = MpvTextureRegistry(registry: engineBridge.pluginRegistry)
      GeneratedPluginRegistrant.register(with: textures)
      if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MpvPictureInPicture") {
        mpvPictureInPicture = MpvPictureInPicture(messenger: registrar.messenger(), textures: textures)
      }
    } else {
      GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DownloadActivity") {
      let channel = FlutterMethodChannel(name: "zangetsu/download_activity", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "observe" else { result(FlutterMethodNotImplemented); return }
        if #available(iOS 16.2, *), let data = call.arguments as? [String: Any] {
          Task { @MainActor in DownloadActivityCoordinator.shared.receive(data, native: false) }
        }
        result(nil)
      }
    }
    // Phone-remote bridge (Keychain pairing, Bonjour discovery, QR scan, Live Activity).
    // No player handler on iPhone: it is only the remote, never the receiver.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppleCompanionServices") {
      AppleCompanionServices.register(messenger: registrar.messenger(), presenter: nil)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DiscordPresenceBridge") {
      discordPresenceBridge?.dispose()
      discordPresenceBridge = DiscordPresenceBridge(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SeekPreviewBridge") {
      seekPreviewBridge = SeekPreviewBridge(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LocalFilesBridge") {
      localFilesBridge = LocalFilesBridge(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PhoneVoiceSearchBridge") {
      phoneVoiceSearchBridge?.dispose()
      phoneVoiceSearchBridge = PhoneVoiceSearchBridge(messenger: registrar.messenger())
    }

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MangayomiCloudflareBridge") {
      let channel = FlutterMethodChannel(
        name: "zangetsu/mihon",
        binaryMessenger: registrar.messenger()
      )
      let bridge = MangayomiCloudflareBridge()
      mangayomiCloudflareBridge = bridge
      channel.setMethodCallHandler { [weak bridge] call, result in
        bridge?.handle(call, result: result) ?? result(FlutterMethodNotImplemented)
      }
    }

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MangaTranslationBridge") {
      let channel = FlutterMethodChannel(
        name: "zangetsu/manga_translation",
        binaryMessenger: registrar.messenger()
      )
      let bridge = MangaTranslationBridge()
      channel.setMethodCallHandler(bridge.handle)
    }

    // Novel-fetch channel: the iOS twin of Android's NovelHttp. The LNReader
    // plugin's HTTP goes through URLSession here instead of Dart's HTTP client,
    // because URLSession rides the system TLS stack (a Safari-like fingerprint)
    // that Cloudflare-gated novel hosts like webnovel.com let through — Dart's
    // fingerprint gets 403'd and no header block fixes that. Dart falls back to
    // its own request if this channel throws, so nothing regresses.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovelHttp") {
      let channel = FlutterMethodChannel(
        name: "zangetsu/novel_http",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { call, result in
        guard call.method == "request" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard let args = call.arguments as? [String: Any],
              let urlStr = args["url"] as? String,
              let url = URL(string: urlStr) else {
          result(FlutterError(code: "bad_args", message: "url required", details: nil))
          return
        }
        let method = (args["method"] as? String ?? "GET").uppercased()
        let headers = args["headers"] as? [String: String] ?? [:]
        let body = args["body"] as? String

        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body = body { req.httpBody = body.data(using: .utf8) }

        // Default session: system cookie storage persists a session/CF cookie
        // between requests, mirroring the Android in-memory jar. HTTPS + follow
        // redirects are the URLSession defaults.
        let task = URLSession.shared.dataTask(with: req) { data, response, error in
          if let error = error {
            DispatchQueue.main.async {
              result(FlutterError(code: "novel_http_failed",
                                  message: error.localizedDescription, details: nil))
            }
            return
          }
          let http = response as? HTTPURLResponse
          let status = http?.statusCode ?? 0
          let finalUrl = http?.url?.absoluteString ?? urlStr
          let bodyStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
          // Response headers travel too: some plugins read a page count,
          // content-type or token off them and fail without one.
          var respHeaders: [String: String] = [:]
          for (k, v) in http?.allHeaderFields ?? [:] {
            if let key = k as? String { respHeaders[key] = String(describing: v) }
          }
          DispatchQueue.main.async {
            result([
              "status": status, "body": bodyStr, "url": finalUrl,
              "headers": respHeaders,
            ])
          }
        }
        task.resume()
      }
    }
  }
}

@available(iOS 16.2, *)
@MainActor
final class DownloadActivityCoordinator {
  static let shared = DownloadActivityCoordinator()
  private var nativeIds = Set<String>()
  private var startedIds = Set<String>()
  private var pending: [(String, DownloadActivityAttributes.ContentState)] = []
  private var draining = false
  private var last: [String: (DownloadActivityAttributes.ContentState, Date)] = [:]

  func receive(_ data: [String: Any], native: Bool) {
    guard let id = data["id"] as? String, !id.isEmpty,
          let status = data["status"] as? String else { return }
    if native && status == "fallback" {
      nativeIds.remove(id)
      return
    }
    if native && ["downloading", "finalizing"].contains(status) { nativeIds.insert(id) }
    let old = last[id]?.0
    let state = DownloadActivityAttributes.ContentState(
      title: data["title"] as? String ?? old?.title ?? "Zangetsu",
      subtitle: data["subtitle"] as? String ?? old?.subtitle ?? "",
      status: status, progress: (data["progress"] as? NSNumber)?.doubleValue
    )
    if !native && nativeIds.contains(id) && !state.isTerminal { return }
    // A delayed Dart finalization/progress event must not reopen a native
    // completion. A new queued/resolving state represents an explicit retry.
    if let old, old.status == "done", !["queued", "resolving", "done"].contains(status) { return }
    if state.isTerminal { nativeIds.remove(id) }
    if ["queued", "resolving"].contains(status), old?.isTerminal == true {
      startedIds.remove(id)
    }
    // Don't flood ActivityKit with repeated progress callbacks. State changes
    // and terminal events bypass the throttle; refresh staleDate on real events.
    let now = Date()
    if let (previous, timestamp) = last[id], previous.status == state.status,
       !state.isTerminal, now.timeIntervalSince(timestamp) < 2 { return }
    if last[id]?.0 == state && state.isTerminal { return }
    last[id] = (state, now)
    pending.removeAll { $0.0 == id && !$0.1.isTerminal }
    pending.append((id, state))
    guard !draining else { return }
    draining = true
    Task { @MainActor in
      while !pending.isEmpty {
        let (id, snapshot) = pending.removeFirst()
        await apply(id, snapshot)
      }
      draining = false
    }
  }

  private func apply(_ id: String, _ state: DownloadActivityAttributes.ContentState) async {
    let existing = Activity<DownloadActivityAttributes>.activities.first { $0.attributes.id == id }
    let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(90))
    if state.isTerminal {
      if state.status != "done" { startedIds.remove(id) }
      if let existing {
        await existing.end(content, dismissalPolicy: state.status == "canceled" ? .immediate : .after(Date().addingTimeInterval(30)))
      }
      return
    }
    if let existing {
      startedIds.insert(id)
      await existing.update(content)
    } else if state.status == "downloading", !startedIds.contains(id),
              UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled {
      if (try? Activity.request(attributes: DownloadActivityAttributes(id: id), content: content, pushType: nil)) != nil {
        startedIds.insert(id)
      }
    }
  }
}
