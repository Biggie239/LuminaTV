import Foundation

private enum MDBListEntryKeys: String, CodingKey { case source, value, votes }
private enum MDBListTitleKeys: String, CodingKey { case ratings }
private enum MDBListAccountKeys: String, CodingKey {
    case username
    case limit = "rate_limit"
    case remaining = "rate_limit_remaining"
    case reset = "rate_limit_reset"
}

/// Nachsichtiger Parser der MDBList-Antworten (B-909). Gelesen wird nur, was die App braucht; alles
/// andere wird **übersprungen, ohne es zu dekodieren** — `url` wechselt den Typ (Zahl, Text, `null`),
/// `score` ist mal Ganz-, mal Kommazahl (Spike 2026-11-23).
///
/// Regeln: Ein einzelner kaputter Eintrag lässt nur sich selbst entfallen. Fehlt `ratings` oder ist
/// es keine Liste, ist das Ergebnis leer. Ist die Antwort kein JSON-Objekt, ist sie kaputt.
enum MDBListDTOs {
    /// Ein Eintrag in `ratings`. Jedes Feld wird einzeln und fehlertolerant gelesen.
    struct RatingEntry: Decodable {
        let source: String?
        let value: Double?
        let votes: Int?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: MDBListEntryKeys.self)
            source = try? container.decodeIfPresent(String.self, forKey: .source)
            value = try? container.decodeIfPresent(Double.self, forKey: .value)
            if let whole = try? container.decodeIfPresent(Int.self, forKey: .votes) {
                votes = whole
            } else if let fractional = try? container.decodeIfPresent(Double.self, forKey: .votes),
                      fractional.isFinite, abs(fractional) < Double(Int.max) {
                votes = Int(fractional)
            } else {
                votes = nil
            }
        }
    }

    /// Ein Element, das beim Dekodieren nie wirft: Misslingt es, bleibt `value` `nil`, und der
    /// umgebende Container rückt trotzdem weiter.
    private struct Lenient<Wrapped: Decodable>: Decodable {
        let value: Wrapped?
        init(from decoder: any Decoder) { value = try? Wrapped(from: decoder) }
    }

    private struct TitleResponse: Decodable {
        let entries: [RatingEntry]

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: MDBListTitleKeys.self)
            let lenient = try? container.decodeIfPresent([Lenient<RatingEntry>].self, forKey: .ratings)
            entries = (lenient ?? []).compactMap(\.value)
        }
    }

    /// Antwort von `GET /user`: nur Name und Kontingent. Alles andere (`store_account_token` und Co.)
    /// wird weder gelesen noch aufbewahrt.
    private struct AccountResponse: Decodable {
        let username: String
        let quota: MDBListQuota?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: MDBListAccountKeys.self)
            username = try container.decode(String.self, forKey: .username)
            quota = MDBListQuota(
                limit: Self.wholeNumber(container, .limit),
                remaining: Self.wholeNumber(container, .remaining),
                resetUnixSeconds: Self.wholeNumber(container, .reset)
            )
        }

        private static func wholeNumber(_ container: KeyedDecodingContainer<MDBListAccountKeys>, _ key: MDBListAccountKeys) -> Int? {
            if let whole = try? container.decodeIfPresent(Int.self, forKey: key) { return whole }
            if let fractional = try? container.decodeIfPresent(Double.self, forKey: key),
               fractional.isFinite, abs(fractional) < Double(Int.max) {
                return Int(fractional)
            }
            return nil
        }
    }

    /// Wertungen einer Titelantwort. Wirft `badResponse`, wenn die Antwort kein JSON-Objekt ist.
    static func ratings(from data: Data) throws -> ExternalRatings {
        let entries: [RatingEntry]
        do {
            entries = try JSONDecoder().decode(TitleResponse.self, from: data).entries
        } catch {
            throw MDBListError.badResponse
        }
        return ratings(from: entries)
    }

    /// Wendet die Zahlenregel je Dienst an. Bei doppelten Quellen gilt der erste brauchbare Eintrag.
    static func ratings(from entries: [RatingEntry]) -> ExternalRatings {
        var result = ExternalRatings()
        for entry in entries {
            switch entry.source {
            case "imdb":
                guard result.imdb == nil, let value = ExternalRatings.imdbValue(entry.value) else { continue }
                let votes = entry.votes.flatMap { $0 >= 0 ? $0 : nil }
                result.imdb = ExternalRatings.IMDb(value: value, votes: votes)
            case "tomatoes":
                if result.rottenTomatoes == nil { result.rottenTomatoes = ExternalRatings.percentValue(entry.value) }
            case "metacritic":
                if result.metacritic == nil { result.metacritic = ExternalRatings.percentValue(entry.value) }
            case "letterboxd":
                if result.letterboxd == nil { result.letterboxd = ExternalRatings.letterboxdValue(entry.value) }
            default:
                continue
            }
        }
        return result
    }

    /// Name und Kontingent einer Kontoantwort. Wirft `badResponse` ohne JSON-Objekt oder `username`.
    static func account(from data: Data) throws -> (username: String, quota: MDBListQuota?) {
        do {
            let response = try JSONDecoder().decode(AccountResponse.self, from: data)
            return (response.username, response.quota)
        } catch {
            throw MDBListError.badResponse
        }
    }
}
