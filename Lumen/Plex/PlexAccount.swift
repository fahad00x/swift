import Foundation

/// plex.tv account API: PIN linking, user info and server discovery.
enum PlexAccount {
    private static let base = "https://plex.tv"

    /// Creates a short 4-character PIN that the user enters at plex.tv/link.
    static func createPin() async throws -> PlexPin {
        guard let url = PlexHTTP.url(base: base, path: "/api/v2/pins", query: [("strong", "false")]) else { throw PlexError.invalidURL }
        return try await PlexHTTP.decode(PlexPin.self, from: PlexHTTP.request(url, method: "POST", token: nil))
    }

    /// The whole «enter the code at plex.tv/link» flow, until a token or cancellation.
    /// Shows one code and keeps it while it is valid: a failed check retries the same code
    /// (a new code per error made it impossible to link, and plex.tv allows only ~25 new
    /// codes per 5 minutes). On «too many requests» (429) it waits before asking again.
    @MainActor
    static func link(onPin: (PlexPin) -> Void, onError: (String?) -> Void) async -> String? {
        while !Task.isCancelled {
            let pin: PlexPin
            do {
                pin = try await createPin()
            } catch is CancellationError {
                return nil
            } catch {
                onError(message(for: error))
                guard (try? await Task.sleep(for: .seconds(backoff(for: error, normal: 5)))) != nil else { return nil }
                continue
            }
            onPin(pin)
            onError(nil)
            let deadline = Date().addingTimeInterval(TimeInterval(pin.expiresIn ?? 900))
            // Every 5 s: at 2 s plex.tv answers 429 within a minute.
            var wait: Double = 5
            while Date() < deadline {
                guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return nil }
                do {
                    let checked = try await checkPin(id: pin.id)
                    if let token = checked.authToken, !token.isEmpty { return token }
                    wait = 5
                    onError(nil)
                } catch is CancellationError {
                    return nil
                } catch {
                    // Same code stays on screen; just ask again a little later.
                    onError(message(for: error))
                    wait = backoff(for: error, normal: 5)
                }
            }
        }
        return nil
    }

    private static func isRateLimited(_ error: Error) -> Bool {
        if case PlexError.http(429) = error { return true }
        return false
    }

    private static func backoff(for error: Error, normal: Double) -> Double {
        isRateLimited(error) ? 30 : normal
    }

    private static func message(for error: Error) -> String {
        isRateLimited(error) ? "plex.tv مشغول حالياً — سنحاول بعد قليل."
                             : "تعذّر الاتصال بـ plex.tv — سنحاول مجدداً."
    }

    static func checkPin(id: Int) async throws -> PlexPin {
        guard let url = PlexHTTP.url(base: base, path: "/api/v2/pins/\(id)") else { throw PlexError.invalidURL }
        return try await PlexHTTP.decode(PlexPin.self, from: PlexHTTP.request(url, token: nil))
    }

    static func user(token: String) async throws -> PlexUser {
        guard let url = PlexHTTP.url(base: base, path: "/api/v2/user") else { throw PlexError.invalidURL }
        return try await PlexHTTP.decode(PlexUser.self, from: PlexHTTP.request(url, token: token))
    }

    static func servers(token: String) async throws -> [PlexResource] {
        guard let url = PlexHTTP.url(base: base, path: "/api/v2/resources",
                                     query: [("includeHttps", "1"), ("includeRelay", "1"), ("includeIPv6", "0")])
        else { throw PlexError.invalidURL }
        let data = try await PlexHTTP.data(for: PlexHTTP.request(url, token: token))
        let all = try JSONDecoder().decode([Lossy<PlexResource>].self, from: data).compactMap(\.value)
        return all.filter(\.isServer).sorted { ($0.owned ? 0 : 1, $0.name) < ($1.owned ? 0 : 1, $1.name) }
    }

    /// Probes every connection of a server in parallel and returns the best reachable one.
    static func bestConnection(for resource: PlexResource, token: String) async -> PlexConnection? {
        let candidates = resource.connections.sorted { $0.priority < $1.priority }
        return await withTaskGroup(of: PlexConnection?.self) { group in
            for connection in candidates {
                group.addTask {
                    guard let url = PlexHTTP.url(base: connection.uri, path: "/identity") else { return nil }
                    let req = PlexHTTP.request(url, token: token)
                    do {
                        try await PlexHTTP.data(for: req, session: PlexHTTP.probeSession)
                        return connection
                    } catch {
                        return nil
                    }
                }
            }
            var best: PlexConnection?
            for await result in group {
                guard let result else { continue }
                if best == nil || result.priority < best!.priority { best = result }
                // A direct local connection can't be beaten; stop waiting for the rest.
                if result.priority == 0 { group.cancelAll(); break }
            }
            return best
        }
    }
}
