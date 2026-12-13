#if os(iOS)
import ActivityKit
import Foundation

/// Shared app/extension schema for TV remote quick access.
/// Compiled into both the Runner app (which starts/updates the Live Activity)
/// and the RemoteActivity widget extension (which renders it), so keep them in sync.
@available(iOS 16.2, *)
struct RemoteActivityAttributes: ActivityAttributes {
    /// Live state pushed from `remoteSnapshot` while the phone controls the TV.
    struct ContentState: Codable, Hashable {
        /// Show title playing on the TV.
        var title: String
        /// Episode label, or a generic "TV remote" caption.
        var episode: String
        /// Whether the TV player is currently playing (drives the play/pause glyph).
        var playing: Bool
    }
    /// Fixed activity label set when the activity is requested.
    var name: String
}
@available(iOS 16.2, *)
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let title: String
        let subtitle: String
        let status: String
        let percent: Int?

        init(title: String, subtitle: String, status: String, progress: Double?) {
            self.title = String(title.prefix(120))
            self.subtitle = String(subtitle.prefix(80))
            self.status = status
            if status == "done" {
                percent = 100
            } else if let progress, progress.isFinite, progress >= 0 {
                percent = Int((min(progress, 1) * 100).rounded(.down))
            } else {
                percent = nil
            }
        }

        var isTerminal: Bool {
            ["done", "failed", "canceled", "paused", "unsupported"].contains(status)
        }

        var label: String {
            switch status {
            case "done": return "Download complete"
            case "failed", "unsupported": return "Download failed"
            case "canceled": return "Canceled"
            case "paused": return "Paused"
            case "finalizing": return "Finalizing"
            case "waitingForNetwork": return "Waiting for network"
            case "retrying": return "Retrying"
            case "queued", "resolving": return "Preparing download"
            default: return "Downloading"
            }
        }
    }
    let id: String
}
#endif
