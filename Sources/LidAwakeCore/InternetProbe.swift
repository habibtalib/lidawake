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
public struct InternetTracker: Sendable {
    public private(set) var downSince: Date?
    private var firstFailure: Date?

    public init() {}

    public mutating func record(reachable: Bool, at now: Date = Date()) {
        if reachable {
            firstFailure = nil
            downSince = nil
        } else if let first = firstFailure {
            if downSince == nil { downSince = first }
        } else {
            firstFailure = now
        }
    }

    /// No network path at all: down straight away.
    public mutating func pathLost(at now: Date = Date()) {
        if downSince == nil { downSince = firstFailure ?? now }
    }
}
