import Foundation
import IPTVModels

public enum M3UParseError: Error, Sendable {
    case emptyPlaylist
    case missingStreamURL
}

public struct M3UParser: Sendable {
    private static let attributeRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"([\w-]+)="([^"]*)""#)
    }()

    public init() {}

    public func parse(_ data: Data) throws -> [ParsedM3UItem] {
        try parsePlaylist(data).items
    }

    public func parse(_ raw: String) throws -> [ParsedM3UItem] {
        try parsePlaylist(raw).items
    }

    /// Vollständiges Parse-Ergebnis inkl. EPG-Adresse aus dem `#EXTM3U`-Kopf (B-114).
    public func parsePlaylist(_ data: Data) throws -> ParsedM3UPlaylist {
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw M3UParseError.emptyPlaylist
        }
        return try parsePlaylist(raw)
    }

    public func parsePlaylist(_ raw: String) throws -> ParsedM3UPlaylist {
        // Führendes UTF-8-BOM entfernen — sonst matcht die #EXTM3U-Kopfzeile nicht und die
        // url-tvg-EPG-Adresse ginge still verloren (Kanäle selbst wären unbetroffen).
        let raw = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { throw M3UParseError.emptyPlaylist }

        var items: [ParsedM3UItem] = []
        var requestHints: [String: StreamRequestHints] = [:]
        var seenURLs = Set<String>()
        let hasHeader = lines[0].uppercased().hasPrefix("#EXTM3U")
        // EPG-Adresse EINMALIG aus der Kopfzeile lesen — O(1), berührt den Per-Item-Pfad nicht.
        let epgURL = hasHeader ? Self.epgURL(fromHeader: lines[0]) : nil
        // Vorgabe-Versatz aus dem Kopf: gilt für jeden Eintrag ohne eigenes `tvg-shift` (B-893 PR 2).
        let headerShift = hasHeader ? Self.shiftSeconds(fromHeader: lines[0]) : nil
        var index = hasHeader ? 1 : 0
        var currentGroup: String?

        while index < lines.count {
            let line = lines[index]
            if line.uppercased().hasPrefix("#EXTGRP:") {
                let value = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespaces)
                currentGroup = value
            } else if line.hasPrefix("#EXTINF:") {
                let metadata = parseEXTINF(line)
                index += 1
                // Zwischen-Direktiven (z.B. #EXTGRP, #EXTDESC, #EXTVLCOPT) zwischen #EXTINF und URL
                // überspringen. Ein inline #EXTGRP gilt NUR für diesen Eintrag (lokal, kein Schreiben
                // in currentGroup) — sonst würde die Gruppe an spätere Einträge oder bei verworfenem
                // Eintrag weiterwandern. #EXTDESC liefert die Beschreibung dieses Eintrags und
                // überschreibt ein `plot`/`tvg-description`-Attribut am EXTINF, falls beides da ist.
                // Ein folgender #EXTINF stoppt die Suche, damit kein Eintrag die URL des nächsten übernimmt.
                var inlineGroup: String?
                var inlinePlot: String?
                // Header dieses Eintrags (B-893): lokal je #EXTINF, damit nichts zum nächsten durchsickert.
                var headers = HeaderCollector()
                while index < lines.count, lines[index].hasPrefix("#"), !lines[index].hasPrefix("#EXTINF:") {
                    let directive = lines[index]
                    let upper = directive.uppercased()
                    if upper.hasPrefix("#EXTGRP:") {
                        inlineGroup = String(directive.dropFirst("#EXTGRP:".count))
                            .trimmingCharacters(in: .whitespaces)
                    } else if upper.hasPrefix("#EXTDESC:") {
                        inlinePlot = Self.nonEmptyPlot(
                            String(directive.dropFirst("#EXTDESC:".count))
                                .trimmingCharacters(in: .whitespaces)
                        )
                    } else {
                        headers.offerDirective(directive, uppercased: upper)
                    }
                    index += 1
                }
                // Kein URL (nächster #EXTINF oder EOF) → Eintrag ohne Stream verwerfen.
                guard index < lines.count, !lines[index].hasPrefix("#") else { continue }
                // `Adresse|Name=Wert&…` (Kodi-Schreibweise): Anhang abtrennen. Er gilt zuletzt.
                let urlLine = Self.splitHeaderAttachment(lines[index], into: &headers)
                guard seenURLs.insert(urlLine).inserted else {
                    index += 1
                    continue
                }
                items.append(ParsedM3UItem(
                    name: metadata.name,
                    url: urlLine,
                    tvgID: metadata.tvgID,
                    tvgName: metadata.tvgName,
                    tvgLogo: metadata.tvgLogo,
                    groupTitle: metadata.groupTitle ?? inlineGroup ?? currentGroup,
                    plot: inlinePlot ?? metadata.plot,
                    // Ein eigenes `tvg-shift="0"` schlägt die Kopf-Vorgabe; 0 selbst heißt „kein Versatz".
                    epgShiftSeconds: (metadata.shiftSeconds ?? headerShift).flatMap { $0 == 0 ? nil : $0 },
                    channelNumber: metadata.channelNumber, isRadio: metadata.isRadio
                ))
                requestHints[urlLine] = headers.hints
            }
            index += 1
        }

        guard !items.isEmpty else { throw M3UParseError.emptyPlaylist }
        return ParsedM3UPlaylist(items: items, epgURL: epgURL, requestHints: requestHints)
    }

    /// Liest die EPG-Adresse aus der `#EXTM3U`-Kopfzeile: `url-tvg` bevorzugt, sonst `x-tvg-url`
    /// (Case-insensitiv, erste nicht-leere gewinnt).
    private static func epgURL(fromHeader header: String) -> String? {
        var attributes: [String: String] = [:]
        let range = NSRange(header.startIndex..., in: header)
        attributeRegex.enumerateMatches(in: header, range: range) { match, _, _ in
            guard let match, match.numberOfRanges == 3,
                  let keyRange = Range(match.range(at: 1), in: header),
                  let valueRange = Range(match.range(at: 2), in: header) else { return }
            attributes[String(header[keyRange]).lowercased()] = String(header[valueRange])
        }
        let candidates = [attributes["url-tvg"], attributes["x-tvg-url"]]
        return candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    /// Vorgabe-Versatz aus der `#EXTM3U`-Kopfzeile: `tvg-shift`, sonst `x-tvg-shift`.
    private static func shiftSeconds(fromHeader header: String) -> Int? {
        var attributes: [String: String] = [:]
        let range = NSRange(header.startIndex..., in: header)
        attributeRegex.enumerateMatches(in: header, range: range) { match, _, _ in
            guard let match, match.numberOfRanges == 3,
                  let keyRange = Range(match.range(at: 1), in: header),
                  let valueRange = Range(match.range(at: 2), in: header) else { return }
            attributes[String(header[keyRange]).lowercased()] = String(header[valueRange])
        }
        return TVGShift.seconds(fromAttribute: attributes["tvg-shift"])
            ?? TVGShift.seconds(fromAttribute: attributes["x-tvg-shift"])
    }

    private struct EXTINFMetadata {
        var name: String
        var tvgID: String?
        var tvgName: String?
        var tvgLogo: String?
        var groupTitle: String?
        var plot: String?
        var shiftSeconds: Int?
        var channelNumber: Int?
        var isRadio = false
    }

    /// Die Attribute, die keine eigene Variable im Schalter von `parseEXTINF` brauchen (Versatz,
    /// Sendernummer, Radio). Eigener Typ, damit der Schalter unter der Komplexitätsgrenze bleibt.
    private struct NumericAttributes {
        var shiftSeconds: Int?
        var channelNumber: Int?
        var isRadio = false

        mutating func offer(key: String, value: String) {
            switch key {
            case "tvg-shift": shiftSeconds = TVGShift.seconds(fromAttribute: value)
            case "tvg-chno": channelNumber = TVGChannelNumber.number(fromAttribute: value)
            // B-893 Teil 3: Nur das Wort „true" (ohne Groß-/Kleinschreibung, getrimmt) zählt —
            // `1`, `yes`, leer und Unsinn nicht. Ein späteres `radio="false"` hebt es wieder auf.
            case "radio": isRadio = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
            default: break
            }
        }
    }

    private func parseEXTINF(_ line: String) -> EXTINFMetadata {
        var tvgID: String?
        var tvgName: String?
        var tvgLogo: String?
        var groupTitle: String?
        var plot: String?
        var numeric = NumericAttributes()

        let range = NSRange(line.startIndex..., in: line)
        Self.attributeRegex.enumerateMatches(in: line, range: range) { match, _, _ in
            guard let match, match.numberOfRanges == 3,
                  let keyRange = Range(match.range(at: 1), in: line),
                  let valueRange = Range(match.range(at: 2), in: line) else { return }
            switch String(line[keyRange]).lowercased() {
            case "tvg-id": tvgID = String(line[valueRange])
            case "tvg-name": tvgName = String(line[valueRange])
            case "tvg-logo": tvgLogo = String(line[valueRange])
            case "group-title": groupTitle = String(line[valueRange])
            case "tvg-description", "plot":
                plot = Self.nonEmptyPlot(String(line[valueRange]))
            case let key: numeric.offer(key: key, value: String(line[valueRange]))
            }
        }

        var name = "Unknown"
        if let commaIndex = line.lastIndex(of: ",") {
            name = String(line[line.index(after: commaIndex)...]).trimmingCharacters(in: .whitespaces)
        }

        return EXTINFMetadata(
            name: name, tvgID: tvgID, tvgName: tvgName, tvgLogo: tvgLogo,
            groupTitle: groupTitle, plot: plot, shiftSeconds: numeric.shiftSeconds,
            channelNumber: numeric.channelNumber, isRadio: numeric.isRadio
        )
    }

    /// Trennt einen `|Name=Wert`-Anhang von der Adresse ab (B-893). Nur wenn hinter dem ersten `|`
    /// ein `Name=Wert` folgt; sonst bleibt die Zeile unverändert Teil der Adresse. Sucht in der
    /// UTF-8-Sicht (O(n), ohne Zeichen-Clustering) — der Pfad läuft für jede Zeile.
    /// Liefert die Adresse ohne Anhang; die Anhang-Header gehen in `headers`.
    private static func splitHeaderAttachment(_ line: String, into headers: inout HeaderCollector) -> String {
        guard let pipe = line.utf8.firstIndex(of: UInt8(ascii: "|")) else { return line }
        let tail = line[pipe...].dropFirst()
        guard let equals = tail.firstIndex(of: "="), equals > tail.startIndex else { return line }
        let head = String(line[..<pipe]).trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty else { return line }
        headers.offerAttachment(String(tail))
        return head
    }

    /// Sammelt die Header-Angaben EINES Eintrags. Positivliste: nur `User-Agent` und `Referer`
    /// (auch `Referrer`); alles andere wird ignoriert. Je Header gewinnt die erste nicht-leere
    /// Angabe in Dateireihenfolge, ein Anhang an der Adresse kommt zuletzt. Die Werte werden erst
    /// in `StreamRequestHints.init?` geprüft; hier steht nichts, was protokolliert würde.
    private struct HeaderCollector {
        private var userAgent: String?
        private var referer: String?

        var hints: StreamRequestHints? { StreamRequestHints(userAgent: userAgent, referer: referer) }

        private mutating func offer(name: String, value: String) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            switch name.trimmingCharacters(in: .whitespaces).lowercased() {
            case "user-agent", "http-user-agent":
                if userAgent == nil { userAgent = value }
            case "referer", "referrer", "http-referer", "http-referrer":
                if referer == nil { referer = value }
            default: break
            }
        }

        /// Verteilt eine Zwischen-Direktive; alle nicht benannten Direktiven bleiben unberührt.
        mutating func offerDirective(_ directive: String, uppercased upper: String) {
            if upper.hasPrefix("#EXTVLCOPT:") {
                offerVLCOption(String(directive.dropFirst("#EXTVLCOPT:".count)))
            } else if upper.hasPrefix("#KODIPROP:") {
                offerKodiProperty(String(directive.dropFirst("#KODIPROP:".count)))
            } else if upper.hasPrefix("#EXTHTTP:") {
                offerHTTPJSON(String(directive.dropFirst("#EXTHTTP:".count)))
            }
        }

        /// `#EXTVLCOPT:http-user-agent=…` / `http-referrer=…` (auch `http-referer`).
        mutating func offerVLCOption(_ rest: String) {
            guard let equals = rest.firstIndex(of: "=") else { return }
            let key = rest[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            guard key.hasPrefix("http-") else { return }
            offer(name: key, value: String(rest[rest.index(after: equals)...]))
        }

        /// `#KODIPROP:inputstream.adaptive.stream_headers=Name=Wert&…` (auch `manifest_headers`).
        mutating func offerKodiProperty(_ rest: String) {
            guard let equals = rest.firstIndex(of: "=") else { return }
            let key = rest[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "inputstream.adaptive.stream_headers"
                || key == "inputstream.adaptive.manifest_headers" else { return }
            offerAttachment(String(rest[rest.index(after: equals)...]))
        }

        /// `Name=Wert&Name=Wert`, Werte prozentdekodiert. Ein nicht dekodierbarer Wert entfällt.
        mutating func offerAttachment(_ pairs: String) {
            for pair in pairs.split(separator: "&") {
                guard let equals = pair.firstIndex(of: "=") else { continue }
                let name = String(pair[..<equals])
                guard let value = String(pair[pair.index(after: equals)...]).removingPercentEncoding else { continue }
                offer(name: name, value: value)
            }
        }

        /// `#EXTHTTP:{"User-Agent":"…","Referer":"…"}`. Nur String-Werte; alles andere entfällt.
        mutating func offerHTTPJSON(_ rest: String) {
            guard let data = rest.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            // Sortiert, damit bei doppelten Schreibweisen (`Referer`/`referer`) das Ergebnis stabil bleibt.
            for key in object.keys.sorted() {
                if let value = object[key] as? String { offer(name: key, value: value) }
            }
        }
    }

    private static func nonEmptyPlot(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
