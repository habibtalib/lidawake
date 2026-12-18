import Foundation

/// Checks real internet access, not just a network path: Wi-Fi with no internet or a captive portal counts as offline.
public enum InternetProbe {
    static let captiveURL = URL(string: "https://captive.apple.com/hotspot-detect.html")!
    static let fallbackURL = URL(string: "https://www.apple.com")!

    /// True when Apple's captive-portal check answers "Success" (or, failing that, apple.com answers at all).
    public static func check(timeout: TimeInterval = 5) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        if let (data, response) = try? await session.data(from: captiveURL), let http = response as? HTTPURLResponse {
            return isCaptiveSuccess(status: http.statusCode, body: data)
        }
        var request = URLRequest(url: fallbackURL)
        request.httpMethod = "HEAD"
        if let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse {
            return (200..<400).contains(http.statusCode)
        }
        return false
    }

    /// A captive portal answers with its own login page instead of "Success".
    public static func isCaptiveSuccess(status: Int, body: Data) -> Bool {
        status == 200 && (String(data: body, encoding: .utf8) ?? "").contains("Success")
    }

    /// Synchronous wrapper for the CLI's polling loop.
    public static func checkBlocking(timeout: TimeInterval = 5) -> Bool {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await check(timeout: timeout)
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout * 2 + 1)
        return box.value
    }

    private final class ResultBox: @unchecked Sendable { var value = false }
}

/// Tracks when the internet went away from a series of probe results.
/// Two failures in a row mark it down; one success clears it.
///
/// Rules read `effectiveDownSince(at:)`, not `downSince`. It hides an outage
/// that may be over but isn't confirmed yet:
/// - while a reconnect settles (`pathRestored`). Right after Wi-Fi rejoins, DHCP and DNS
///   are often not ready, so an early failed probe must not keep the old outage alive.
/// - when no probe has answered recently. A `downSince` kept from long ago (probing
///   paused while LidAwake was off) would otherwise turn LidAwake off the moment it
///   is switched on.
public struct InternetTracker: Sendable {
    /// After a reconnect, failures this soon are ignored and the outage is hidden.
    public static let settle: TimeInterval = 30
    /// With a network path up, a result older than this says nothing about now.
    public static let staleAfter: TimeInterval = 150

    public private(set) var downSince: Date?
    private var firstFailure: Date?
    private var restoredAt: Date?
    private var lastResult: Date?
    private var pathDown = false

    public init() {}

    public mutating func record(reachable: Bool, at now: Date = Date()) {
        lastResult = now
        if reachable {
            firstFailure = nil
            downSince = nil
            restoredAt = nil
            return
        }
        if let restoredAt, now.timeIntervalSince(restoredAt) < Self.settle { return } // still joining
        restoredAt = nil
        if let first = firstFailure {
            if downSince == nil { downSince = first }
        } else {
            firstFailure = now
        }
    }

    /// No network path at all: down straight away.
    public mutating func pathLost(at now: Date = Date()) {
        pathDown = true
        restoredAt = nil
        lastResult = now
        if downSince == nil { downSince = firstFailure ?? now }
    }

    /// A network path is back. Only a probe can say whether the internet is.
    public mutating func pathRestored(at now: Date = Date()) {
        pathDown = false
        if downSince != nil || firstFailure != nil { restoredAt = now }
    }

    /// When the internet went away, as the rules should see it (nil = up or unknown).
    public func effectiveDownSince(at now: Date = Date()) -> Date? {
        guard let downSince else { return nil }
        if pathDown { return downSince }
        if let restoredAt, now.timeIntervalSince(restoredAt) < Self.settle { return nil }
        guard let lastResult, now.timeIntervalSince(lastResult) <= Self.staleAfter else { return nil }
        return downSince
    }
}
