import Foundation

/// The forecast's air for a place, and for its area's visible sunrise, ready made: one request to our own server beside its copy of the
/// weather models, instead of the ground heights, the forecasts and the sea temperatures it is made of. (server-air.js)
struct ServerAir: Sendable {
    struct Place: Codable, Sendable {
        let model: String
        let fallbackModel: String?
        let cell: [Double]?
        let table: ProviderSnapshot
    }
    let place: Place
    /// nil when the area's vantage points aren't known there yet (the first to ask).
    let netz: NetzAir?

    private struct Answer: Codable {
        let version: Int
        /// The last day (ISO).
        let through: String
        let status: OpenMeteoServerStatus
        let place: Place
        let netz: NetzAir?
    }

    /// nil when anything is wrong with the answer (none, another version, days missing): the air is then put together here. Not asked for
    /// humidity, which our copy of the models has none of. `through`: the last day wanted.
    static func request(_ env: DataEnvironment, _ lat: Double, _ lon: Double, humidity: Bool, seaSurface: Bool, through: PlainDate) async -> ServerAir? {
        guard !humidity, !env.openMeteoServerURL.isEmpty, env.isOnline(), await env.openMeteoServerUp() else { return nil }
        let url = "\(env.openMeteoServerURL)/v1/air?latitude=\(jsFixed(lat, 5))&longitude=\(jsFixed(lon, 5))\(seaSurface ? "&sea=1" : "")"
        // whichever is first; not a task group, which would wait for the other all the same
        let first = FirstAnswer<ServerAir?>()
        return await withCheckedContinuation { done in
            first.wait(done)
            Task {
                guard let r = try? await env.askServer(url), let a = try? JSONDecoder().decode(Answer.self, from: r.body),
                      a.version == airVersion, a.through >= through.description else { return first.take(nil) }
                await env.openMeteoServer.note(a.status, now: env.now())
                first.take(ServerAir(place: a.place, netz: a.netz))
            }
            // a server that hangs: its status, given up on much sooner than an answer, says so
            Task { if await env.openMeteoServerStatus() == nil { first.take(nil) } }
        }
    }
}

/// Resumes a continuation with the first of several answers.
private final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<T, Never>?
    func wait(_ c: CheckedContinuation<T, Never>) { lock.lock(); waiting = c; lock.unlock() }
    func take(_ v: T) {
        lock.lock()
        let c = waiting
        waiting = nil
        lock.unlock()
        c?.resume(returning: v)
    }
}
