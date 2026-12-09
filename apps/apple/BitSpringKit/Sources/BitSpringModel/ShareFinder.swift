import Foundation
import Network
import os

/// Computers with shared folders, as Bonjour announces them (`_smb._tcp`, NSBonjourServices in
/// the iPhone's Info.plist), each resolved to its IPv4 address. For the iPhone: the core's own
/// search (an mDNS query from a socket, network_discover) sends multicast, which iOS allows only
/// with Apple's multicast entitlement; Bonjour through the system needs none. The Mac has the
/// core's.
public enum ShareFinder {
    /// What answers within `wait`.
    public static func find(wait: Duration = .seconds(3)) async -> [FoundShare] {
        let queue = DispatchQueue(label: "bitspring.share-finder")
        let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
        let seen = OSAllocatedUnfairLock<[NWBrowser.Result]>(initialState: [])
        browser.browseResultsChangedHandler = { results, _ in
            seen.withLock { $0 = Array(results) }
        }
        browser.start(queue: queue)
        try? await Task.sleep(for: wait)
        browser.cancel()
        let services: [(NWEndpoint, String)] = seen.withLock { $0 }.compactMap { result in
            guard case .service(let name, _, _, _) = result.endpoint else { return nil }
            return (result.endpoint, name)
        }
        return await withTaskGroup(of: FoundShare?.self) { group in
            for (endpoint, name) in services {
                group.addTask { await resolve(endpoint, name: name) }
            }
            var out: [FoundShare] = []
            for await share in group {
                if let share, !out.contains(where: { $0.host == share.host }) { out.append(share) }
            }
            return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// The service's IPv4 address: a connection to it, given up after two seconds.
    private static func resolve(_ endpoint: NWEndpoint, name: String) async -> FoundShare? {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "bitspring.share-finder.resolve")
        return await withCheckedContinuation { (done: CheckedContinuation<FoundShare?, Never>) in
            let answered = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (FoundShare?) -> Void = { share in
                let first = answered.withLock { was in
                    defer { was = true }
                    return !was
                }
                guard first else { return }
                connection.cancel()
                done.resume(returning: share)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint {
                        var address = "\(host)"
                        // (No interface suffix: "fe80::1%en0".)
                        if let cut = address.firstIndex(of: "%") { address = String(address[..<cut]) }
                        finish(FoundShare(host: address, name: name))
                    } else {
                        finish(nil)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) { finish(nil) }
        }
    }
}
