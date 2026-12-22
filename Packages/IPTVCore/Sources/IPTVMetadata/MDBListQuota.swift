import Foundation

/// Tageskontingent eines MDBList-Kontos (B-909). Gehört dem Nutzer und wird mit seinen anderen
/// Werkzeugen geteilt.
///
/// Quellen: die Kopfzeilen `X-RateLimit-Limit`/`-Remaining`/`-Reset` einer Titelantwort (Reset in
/// Unix-Sekunden) oder die Felder `rate_limit`, `rate_limit_remaining`, `rate_limit_reset` im
/// Antworttext des Kontoabrufs. **Nur gültig, wenn alle drei Werte da und nicht negativ sind** —
/// ein halber Stand wäre schlimmer als keiner.
public struct MDBListQuota: Sendable, Equatable, Codable {
    public var limit: Int
    public var remaining: Int
    public var resetAt: Date

    public init(limit: Int, remaining: Int, resetAt: Date) {
        self.limit = limit
        self.remaining = remaining
        self.resetAt = resetAt
    }

    /// `nil`, wenn ein Wert fehlt oder negativ ist.
    init?(limit: Int?, remaining: Int?, resetUnixSeconds: Int?) {
        guard let limit, let remaining, let resetUnixSeconds,
              limit >= 0, remaining >= 0, resetUnixSeconds >= 0 else { return nil }
        self.init(limit: limit, remaining: remaining, resetAt: Date(timeIntervalSince1970: TimeInterval(resetUnixSeconds)))
    }

    init?(headersOf response: MDBListTransport.Response) {
        self.init(
            limit: response.rateLimitLimit, remaining: response.rateLimitRemaining,
            resetUnixSeconds: response.rateLimitReset
        )
    }
}
