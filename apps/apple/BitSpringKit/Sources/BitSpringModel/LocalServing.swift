import Foundation
#if os(macOS)
import Security
#endif

/// Whether this build may take connections from the local network: network players (UPnP/DLNA,
/// Chromecast) fetch the music from a small server in the core, and the phone remote is a page
/// it serves. Neither works without that, so neither shows where it can't.
///
/// The Mac App Store build is sandboxed without `com.apple.security.network.server`: App Review
/// refused 0.28.1 under 2.4.5, its automated check finding no use for it. That build
/// goes without network players and the phone remote; the website build (not sandboxed) and the
/// iPhone (no such entitlement there) keep both. Read from the app's own signature, so
/// AppStore.entitlements alone decides.
public enum LocalServing {
    public static let allowed: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return true }
        func entitled(_ name: String) -> Bool {
            (SecTaskCopyValueForEntitlement(task, name as CFString, nil) as? Bool) == true
        }
        return !entitled("com.apple.security.app-sandbox") || entitled("com.apple.security.network.server")
        #else
        return true
        #endif
    }()
}
