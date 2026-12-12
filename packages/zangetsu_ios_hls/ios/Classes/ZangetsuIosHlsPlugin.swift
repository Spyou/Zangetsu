import Flutter
import Foundation
import UIKit

/// A single system-owned transfer session shared by the foreground and worker
/// Flutter engines. The system can deliver events before either engine exists.
public final class ZangetsuIosHlsPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "zangetsu/ios_hls", binaryMessenger: registrar.messenger()
        )
        registrar.addMethodCallDelegate(ZangetsuIosHlsPlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let arguments = call.arguments as? [String: Any] else {
            result(false)
            return
        }
        switch call.method {
        case "transfer":
            guard let data = try? JSONSerialization.data(withJSONObject: arguments),
                  let plan = try? JSONDecoder().decode(HlsTransfer.Plan.self, from: data)
            else {
                result(false)
                return
            }
            HlsTransfer.shared.submit(plan, result: result)
        case "attach":
            guard let id = arguments["id"] as? String else {
                result(false)
                return
            }
            HlsTransfer.shared.attach(id, result: result)
        case "cancel", "pause":
            if let id = arguments["id"] as? String {
                HlsTransfer.shared.cancel(id, discard: call.method == "cancel")
            }
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    public static func handleBackgroundEvents(
        _ identifier: String, completion: @escaping () -> Void
    ) -> Bool {
        guard identifier == HlsTransfer.sessionIdentifier else { return false }
        HlsTransfer.shared.reconnect(completion)
        return true
    }
}

private final class HlsTransfer: NSObject, URLSessionDownloadDelegate {
    struct Plan: Codable {
        let id: String
        let identity: String
        let urls: [URL]
        let headers: [String: String]
        let output: String
        let fragmented: Bool
        let connections: Int
        let subtitleRecords: String?
    }

    static let shared = HlsTransfer()
    static let sessionIdentifier = (Bundle.main.bundleIdentifier ?? "com.spyou.watch-app") + ".hls-v1"

    private let files = FileManager.default
    private let queue = DispatchQueue(label: "zangetsu.download.ios")
    private var completions: [String: [FlutterResult]] = [:]
    private var sessionCompletion: (() -> Void)?
    private var activeTasks: [String: Set<Int>] = [:]
    private var pendingIndices: [String: [Int]] = [:]
    private var pausing: Set<String> = []
    private var restored = false
    private var restoring = false

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 4
        let delegates = OperationQueue()
        delegates.maxConcurrentOperationCount = 1
        delegates.underlyingQueue = queue
        return URLSession(configuration: config, delegate: self, delegateQueue: delegates)
    }()

    private var root: URL {
        files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zangetsu-hls-v1", isDirectory: true)
    }

    private var documents: URL {
        files.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func submit(_ plan: Plan, result: @escaping FlutterResult) {
        queue.async {
            guard self.valid(plan), !self.pausing.contains(plan.id) else {
                self.reply([result], false)
                return
            }
            do {
                let existing = self.load(plan.id)
                if let existing, existing.identity != plan.identity {
                    // Let the custom pipeline handle a changed source, while
                    // cancelling resources from the old native transfer.
                    self.cancelOnQueue(plan.id)
                    self.reply([result], false)
                    return
                }
                if existing == nil {
                    try self.files.createDirectory(
                        at: self.folder(plan.id), withIntermediateDirectories: true,
                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
                    )
                    try JSONEncoder().encode(plan).write(to: self.planFile(plan.id), options: .atomic)
                }
                self.completions[plan.id, default: []].append(result)
                self.restoreTasks()
                if self.restored { self.schedule(plan) }
            } catch {
                self.reply([result], false)
            }
        }
    }

    func reconnect(_ completion: @escaping () -> Void) {
        queue.async {
            self.sessionCompletion = completion
            self.restoreTasks()
        }
    }

    func attach(_ id: String, result: @escaping FlutterResult) {
        queue.async {
            guard let plan = self.load(id) else {
                self.reply([result], false)
                return
            }
            self.submit(plan, result: result)
        }
    }

    func cancel(_ id: String, discard: Bool) {
        queue.async {
            self.activity(id, status: discard ? "canceled" : "paused")
            self.cancelOnQueue(id, discard: discard)
        }
    }

    private func cancelOnQueue(_ id: String, discard: Bool = true) {
        guard safeComponent(id), !pausing.contains(id) else { return }
        activity(id, status: "fallback")
        if discard { try? files.removeItem(at: folder(id)) }
        pendingIndices.removeValue(forKey: id)
        pausing.insert(id)
        let callbacks = completions.removeValue(forKey: id) ?? []
        session.getAllTasks { tasks in
            self.queue.async {
                for task in tasks where self.taskKey(task)?.id == id { task.cancel() }
                self.activeTasks.removeValue(forKey: id)
                self.pausing.remove(id)
                self.reply(callbacks, false)
            }
        }
    }

    private func restoreTasks() {
        guard !restored, !restoring else { return }
        restoring = true
        session.getAllTasks { tasks in
            self.queue.async {
                for task in tasks {
                    guard let key = self.taskKey(task), self.load(key.id) != nil else {
                        task.cancel()
                        continue
                    }
                    self.activeTasks[key.id, default: []].insert(key.index)
                }
                self.restored = true
                self.restoring = false
                let folders = (try? self.files.contentsOfDirectory(atPath: self.root.path)) ?? []
                for id in folders {
                    if let plan = self.load(id) { self.schedule(plan) }
                }
            }
        }
    }

    private func schedule(_ plan: Plan) {
        guard restored, !pausing.contains(plan.id) else { return }
        guard let job = journalJob(plan.id) else {
            cancelOnQueue(plan.id)
            return
        }
        guard job["paused"] as? Bool != true else { return }
        if files.fileExists(atPath: marker(plan.id).path) {
            succeed(plan)
            return
        }
        let active = activeTasks[plan.id] ?? []
        if pendingIndices[plan.id] == nil {
            pendingIndices[plan.id] = plan.urls.indices.reversed().filter {
                !active.contains($0) && !files.fileExists(atPath: segment(plan.id, $0).path)
            }
        }
        let completed = plan.urls.count - active.count - (pendingIndices[plan.id]?.count ?? 0)
        activity(plan.id, status: "downloading", progress: Double(max(0, completed)) / Double(plan.urls.count))
        var slots = max(1, min(16, plan.connections)) - active.count
        while slots > 0, let index = pendingIndices[plan.id]?.popLast() {
            var request = URLRequest(url: plan.urls[index])
            for (field, value) in plan.headers { request.setValue(value, forHTTPHeaderField: field) }
            let task = session.downloadTask(with: request)
            task.taskDescription = "\(plan.id):\(index)"
            activeTasks[plan.id, default: []].insert(index)
            slots -= 1
            task.resume()
        }
        if activeTasks[plan.id]?.isEmpty != false && pendingIndices[plan.id]?.isEmpty == true {
            do {
                activity(plan.id, status: "finalizing", progress: 1)
                try publish(plan)
                succeed(plan)
            } catch {
                cancelOnQueue(plan.id)
            }
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let key = taskKey(downloadTask), let plan = load(key.id),
              !pausing.contains(key.id), plan.urls.indices.contains(key.index),
              let job = journalJob(key.id), job["paused"] as? Bool != true else { return }
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
              let offset = mediaOffset(location, fragmented: plan.fragmented)
        else {
            cancelOnQueue(key.id)
            return
        }
        do {
            let target = segment(key.id, key.index)
            let staging = target.appendingPathExtension("part")
            try? files.removeItem(at: staging)
            if offset == 0 {
                try files.moveItem(at: location, to: staging)
            } else {
                try concatenate([(location, offset)], into: staging)
            }
            _ = try files.replaceItemAtIfPresent(target, with: staging)
        } catch {
            cancelOnQueue(key.id)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let key = taskKey(task), let plan = load(key.id),
              !pausing.contains(key.id), activeTasks[key.id]?.contains(key.index) == true
        else { return }
        activeTasks[key.id]?.remove(key.index)
        if error != nil || !files.fileExists(atPath: segment(key.id, key.index).path) {
            cancelOnQueue(key.id)
        } else {
            schedule(plan)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let completion = sessionCompletion
        sessionCompletion = nil
        DispatchQueue.main.async { completion?() }
    }

    private func publish(_ plan: Plan) throws {
        var output = documents.appendingPathComponent(plan.output)
        if plan.fragmented { output = output.deletingPathExtension().appendingPathExtension("mp4") }
        if files.fileExists(atPath: output.path) {
            // A crash can occur after the final rename and before the marker.
            // This path belongs to this job's private staging directory.
            try files.removeItem(at: output)
        }
        let partial = output.appendingPathExtension("native-part")
        defer { try? files.removeItem(at: partial) }
        try? files.removeItem(at: partial)
        try concatenate(plan.urls.indices.map { (segment(plan.id, $0), 0) }, into: partial)
        guard let job = journalJob(plan.id), job["paused"] as? Bool != true
        else { throw CocoaError(.userCancelled) }
        try files.replaceItemAtIfPresent(output, with: partial)
        let marker = marker(plan.id)
        try files.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        var record: [String: Any] = [
            "id": plan.id, "status": "done", "filePath": output.path, "needsFinalize": false,
        ]
        if let subtitles = plan.subtitleRecords,
           let records = try? JSONSerialization.jsonObject(with: Data(subtitles.utf8)) {
            record["subtitles"] = records
        }
        try JSONSerialization.data(withJSONObject: record).write(to: marker, options: .atomic)
    }

    private func succeed(_ plan: Plan) {
        activity(plan.id, status: "done", progress: 1)
        try? files.removeItem(at: folder(plan.id))
        activeTasks.removeValue(forKey: plan.id)
        pendingIndices.removeValue(forKey: plan.id)
        reply(completions.removeValue(forKey: plan.id) ?? [], true)
    }

    // Native URLSession callbacks also run when no Flutter engine is present.
    // Only send display metadata, never source URLs or headers.
    private func activity(_ id: String, status: String, progress: Double? = nil) {
        let job = journalJob(id)
        var info: [String: Any] = ["id": id, "status": status]
        if let title = job?["showTitle"] as? String { info["title"] = title }
        if let subtitle = (job?["notificationSubtitle"] ?? job?["label"]) as? String {
            info["subtitle"] = subtitle
        }
        if let progress { info["progress"] = progress }
        NotificationCenter.default.post(name: Notification.Name("zangetsu.nativeDownloadActivity"), object: nil, userInfo: info)
    }

    private func concatenate(_ inputs: [(URL, UInt64)], into output: URL) throws {
        guard files.createFile(atPath: output.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let destination = try FileHandle(forWritingTo: output)
        defer { try? destination.close() }
        for (url, offset) in inputs {
            let source = try FileHandle(forReadingFrom: url)
            defer { try? source.close() }
            try source.seek(toOffset: offset)
            while let data = try source.read(upToCount: 256 * 1024), !data.isEmpty {
                try destination.write(contentsOf: data)
            }
        }
        try destination.synchronize()
    }

    private func mediaOffset(_ location: URL, fragmented: Bool) -> UInt64? {
        guard let source = try? FileHandle(forReadingFrom: location) else { return nil }
        defer { try? source.close() }
        guard let data = try? source.read(upToCount: 128 * 1024) else { return nil }
        let bytes = [UInt8](data)
        if fragmented {
            guard bytes.count >= 8 else { return nil }
            let box = String(decoding: bytes[4..<8], as: UTF8.self)
            return ["ftyp", "styp", "moof", "moov", "sidx"].contains(box) ? 0 : nil
        }
        guard bytes.count >= 377 else { return nil }
        for offset in 0..<(bytes.count - 376) {
            if bytes[offset] == 0x47, bytes[offset + 188] == 0x47, bytes[offset + 376] == 0x47 {
                return UInt64(offset)
            }
        }
        return nil
    }

    private func valid(_ plan: Plan) -> Bool {
        safeComponent(plan.id) && !plan.urls.isEmpty && plan.urls.count <= 10_000
            && plan.urls.allSatisfy { $0.scheme == "https" || $0.scheme == "http" }
            && plan.output.hasPrefix("Zangetsu/")
            && !plan.output.split(separator: "/").contains("..")
            && !plan.headers.keys.contains { $0.caseInsensitiveCompare("Range") == .orderedSame }
    }

    private func safeComponent(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".."
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || $0 == 45 || $0 == 46 || $0 == 95
            }
    }

    private func taskKey(_ task: URLSessionTask) -> (id: String, index: Int)? {
        guard let parts = task.taskDescription?.split(separator: ":"), parts.count == 2,
              let index = Int(parts[1]), safeComponent(String(parts[0])) else { return nil }
        return (String(parts[0]), index)
    }

    private func load(_ id: String) -> Plan? {
        guard safeComponent(id), let data = try? Data(contentsOf: planFile(id)),
              let plan = try? JSONDecoder().decode(Plan.self, from: data), plan.id == id,
              valid(plan) else { return nil }
        return plan
    }

    private func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    private func planFile(_ id: String) -> URL { folder(id).appendingPathComponent("plan.json") }
    private func segment(_ id: String, _ index: Int) -> URL {
        folder(id).appendingPathComponent("\(index).segment")
    }
    private func journal(_ id: String) -> URL {
        let name = Data(id.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        return documents.appendingPathComponent("Zangetsu/.jobs/\(name).json")
    }
    private func journalJob(_ id: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: journal(id)),
              let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return envelope["job"] as? [String: Any]
    }

    private func marker(_ id: String) -> URL {
        documents.appendingPathComponent("Zangetsu/.results/\(id).json")
    }

    private func reply(_ callbacks: [FlutterResult], _ success: Bool) {
        DispatchQueue.main.async { for callback in callbacks { callback(success) } }
    }
}

private extension FileManager {
    @discardableResult
    func replaceItemAtIfPresent(_ target: URL, with staging: URL) throws -> URL? {
        if fileExists(atPath: target.path) { return try replaceItemAt(target, withItemAt: staging) }
        try moveItem(at: staging, to: target)
        return target
    }
}
