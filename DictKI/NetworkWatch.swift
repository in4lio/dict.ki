import Foundation
import Network
import Observation

/// Whether the phone has a network at all. The weights of a model are downloaded by the system: without a network the
/// download neither fails nor says anything, it waits and goes on by itself. So the row of the model says that it
/// waits (the owner, 26 December 2026: "the download stopped, and no message came").
@MainActor
@Observable
final class NetworkWatch {
    /// True until the system says otherwise: nothing claims to wait before the first answer. `-autooffline` says
    /// there is no network, for a screenshot.
    private(set) var online = !ProcessInfo.processInfo.arguments.contains("-autooffline")
    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        guard online else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            // Offline only when the system says that no path can be had. A path that needs a connection made first
            // may well carry the download, and "waits" over a running download is the worse mistake.
            let online = path.status != .unsatisfied
            Task { @MainActor in
                // Only a change is written: the system reports a path more often than its status changes.
                if let self, self.online != online { self.online = online }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.mobiusprompt.dictki.network"))
    }
}
