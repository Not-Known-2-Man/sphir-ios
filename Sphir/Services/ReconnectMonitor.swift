//
//  ReconnectMonitor.swift
//  Sphir
//
//  Calls back when the internet returns while the app is open.
//

import Network

@MainActor
final class ReconnectMonitor {
    private let monitor = NWPathMonitor()
    private var wasOffline = false

    init(onReconnect: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                if online, self.wasOffline { onReconnect() }
                self.wasOffline = !online
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }
}
