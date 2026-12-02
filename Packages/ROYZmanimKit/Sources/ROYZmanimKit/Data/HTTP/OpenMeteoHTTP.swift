import Foundation

/// What Open-Meteo last said about this client's quota (its X-RateLimit-* headers; the forecast API sends them, the
/// marine and air-quality APIs don't). The headers cover the per-minute window only (600 calls); the hourly (5,000)
/// and daily (10,000) limits answer 429 with a Retry-After when reached. (open-meteo-atmosphere.js)
actor OpenMeteoQuota {
    var remaining = Double.nan
    var resetAt = 0.0
    var blockedUntil = 0.0

    func callsLeft(now: Double) -> Double {
        if blockedUntil > now { return 0 }
        return remaining.isFinite && resetAt > now ? remaining : .infinity
    }

    func blocked(now: Double) -> Double { blockedUntil > now ? blockedUntil : 0 }

    func block(until t: Double) { blockedUntil = t }

    func note(_ r: HTTPResponse, now: Double) {
        guard let rem = r.header("x-ratelimit-remaining"), let remaining = Double(rem.trimmingCharacters(in: .whitespaces)) else { return }
        self.remaining = remaining
        let reset = r.header("x-ratelimit-reset").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        resetAt = now + (reset ?? 60) * 1000
    }
}

/// Open-Meteo answered 429 (over a limit): ask again after `retryAfterS` seconds.
public struct OpenMeteoRateLimitError: Error, LocalizedError {
    public let message: String
    public let retryAfterS: Double
    public var errorDescription: String? { message }
}

/// Retry-After at most this long is waited out within the request; a longer one fails it.
private let maxInlineWaitS = 30.0

extension DataEnvironment {
    /// Calls left in the current per-minute window as far as known (Infinity when no answer has said).
    func openMeteoCallsLeft() async -> Double { await quota.callsLeft(now: now()) }

    /// When Open-Meteo's last 429 said to ask again (epoch ms), or 0 once that has passed.
    public func openMeteoBlockedUntil() async -> Double { await quota.blocked(now: now()) }

    /// GET a JSON answer from Open-Meteo, with clear errors and retries for passing trouble (`getOpenMeteoJson`):
    /// a 200 with a plain-text body, a timeout, a network error and 5xx are retried `retries` times; 4xx is not; 429
    /// is retried after a short Retry-After, while a long one blocks every Open-Meteo request until it has passed.
    func openMeteoJSON(_ url: String, retries: Int = 1, retryDelayS: Double = 2, timeout: TimeInterval = 60) async throws -> JSONValue {
        var attempt = 0
        while true {
            let blocked = await quota.blocked(now: now())
            if blocked > 0 {
                throw OpenMeteoRateLimitError(message: "Open-Meteo limit reached (waiting for its Retry-After)",
                                              retryAfterS: ((blocked - now()) / 1000).rounded(.up))
            }
            var retryable = true
            var wait = retryDelayS * Double(attempt + 1)
            do {
                let r = try await get(url, timeout: timeout)
                await quota.note(r, now: now())
                let text = r.text
                if r.status == 429 {
                    let after = r.header("retry-after").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    let s = after.map { $0.isFinite && $0 > 0 ? $0 : 60 } ?? 60
                    if s > maxInlineWaitS || attempt >= retries {
                        await quota.block(until: now() + s * 1000)
                        throw OpenMeteoRateLimitError(message: "Open-Meteo limit reached (HTTP 429; ask again in \(JSFormat.string(s)) s)", retryAfterS: s)
                    }
                    wait = s
                    throw DataError.message("Open-Meteo limit reached (HTTP 429)")
                }
                let j: JSONValue
                do { j = try JSONValue.parse(r.body) } catch {
                    retryable = r.ok || r.status >= 500
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    throw DataError.message("Open-Meteo request failed (HTTP \(r.status): \(t.isEmpty ? "empty response" : String(t.prefix(120))))")
                }
                if !r.ok || (j["error"]?.truthy ?? false) {
                    retryable = r.status >= 500
                    let reason = j["reason"]?.string.map { ": \($0)" } ?? ""
                    throw DataError.message("Open-Meteo request failed (HTTP \(r.status)\(reason))")
                }
                return j
            } catch {
                if error is OpenMeteoRateLimitError || !retryable || attempt >= retries || !isOnline() { throw error }
                try await sleep(wait)
            }
            attempt += 1
        }
    }
}
