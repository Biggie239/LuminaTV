#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// **Der Nutzerschalter an der Schreibstelle des Titel-Sterns** (B-908 P7-4): Ein Tipp wird nur angenommen,
/// wenn der Schalter an ist **und** seine Wechsel-Epoche die des Tipps ist. Die Prüfung sitzt im angemeldeten Abschnitt des
/// Repository-Aktors, nicht erst im späten Neuzeichnen der Oberfläche. Der Schalter ist Prozesszustand (`UserDefaults.standard`,
/// das Repository liest dort); die Suite hängt deshalb im seriellen Stamm der Stempel-Suiten und stellt ihn wieder her.
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit und Nutzerschalter (B-908 P7-4)") @MainActor struct TitleFavoriteSwitch {
        private func restoring<T>(_ body: () async throws -> T) async rethrows -> T {
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            TitleGroupingUserSetting.setEnabled(true)
            return try await body()
        }

        /// Wechselt den Schalter **nach der Mitgliedslesung**, vor der Annahme: noch kein Neuzeichnen, keine Oberfläche.
        private func probe(_ change: @escaping @Sendable () -> Void) -> FavoriteRepository.TitleFavoriteProbe {
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = change
            return probe
        }

        @Test func kontrolleOhneWechselWirdAngenommen() async throws {
            try await restoring {
                let bed = try FavoriteBed()
                let outcome = try await bed.tap(.on, stream: "11")
                #expect(outcome == .applied)
                #expect(try bed.anchors() == ["11"])
            }
        }

        /// Aus nach der Mitgliedslesung: kein Anlegen. Rot, wenn die Annahme den Schalter nicht prüft.
        @Test func ausNachDerMitgliedslesungLegtKeineZeileAn() async throws {
            try await restoring {
                let bed = try FavoriteBed()
                let ticket = await bed.run { bed.ticket(.on, stream: "11") }
                let outcome = try await bed.set(ticket, probe: probe { TitleGroupingUserSetting.setEnabled(false) })
                #expect(outcome == .rejected(.gate))
                #expect(try bed.anchors().isEmpty)
            }
        }

        /// Aus nach der Mitgliedslesung beim Entfernen: keine Fassungszeile verschwindet.
        @Test func ausNachDerMitgliedslesungLoeschtKeineFassungszeile() async throws {
            try await restoring {
                let bed = try FavoriteBed()
                try bed.favorite("11", key: bed.key)
                try bed.favorite("12", key: bed.key)
                let before = try bed.snapshot()
                let ticket = await bed.run { bed.ticket(.off, stream: "11") }
                let outcome = try await bed.set(ticket, probe: probe { TitleGroupingUserSetting.setEnabled(false) })
                #expect(outcome == .rejected(.gate))
                #expect(try bed.snapshot() == before)
            }
        }

        /// Aus und wieder An nach der Mitgliedslesung: Der Schalter steht wieder auf „an“, die Epoche ist aber eine andere.
        @Test func ausUndWiederAnNachDerMitgliedslesungLehntAb() async throws {
            try await restoring {
                let bed = try FavoriteBed()
                let ticket = await bed.run { bed.ticket(.on, stream: "11") }
                let outcome = try await bed.set(ticket, probe: probe {
                    TitleGroupingUserSetting.setEnabled(false)
                    TitleGroupingUserSetting.setEnabled(true)
                })
                #expect(outcome == .rejected(.gate))
                #expect(try bed.anchors().isEmpty)
            }
        }

        /// Ein Ticket, das vor dem Wechsel gebaut wurde, gilt auch bei später Annahme nicht mehr (Aus und An davor).
        @Test func ticketVorDemWechselGiltNichtMehr() async throws {
            try await restoring {
                let bed = try FavoriteBed()
                let ticket = await bed.run { bed.ticket(.on, stream: "11") }
                TitleGroupingUserSetting.setEnabled(false)
                TitleGroupingUserSetting.setEnabled(true)
                let outcome = try await bed.set(ticket)
                #expect(outcome == .rejected(.gate))
                #expect(try bed.anchors().isEmpty)
            }
        }

        /// Dasselbe Setzen desselben Wertes ist kein Wechsel: Die Epoche bleibt, der Tipp wird angenommen.
        @Test func gleicherWertIstKeinWechsel() async throws {
            try await restoring {
                let bed = try FavoriteBed()
                let before = TitleGroupingUserSetting.generation
                TitleGroupingUserSetting.setEnabled(true)
                #expect(TitleGroupingUserSetting.generation == before)
                let outcome = try await bed.tap(.on, stream: "11")
                #expect(outcome == .applied)
            }
        }

        /// SA2 (a), Charakterisierung (B-908 P7-4, Plan §31.8): Der Titel-Stern wird bei „an“ entfernt (alle Fassungen verlieren ihre
        /// Zeile), danach „aus“ und wieder „an“: Die Zeilen der anderen Fassungen bleiben weg, die Listen zeigen nichts, und der
        /// Wechsel schreibt nichts. Hier, weil der Tipp den Prozesszustand des Schalters liest (serieller Stamm).
        @Test func sa2aTitelSternEntferntDannSchalterwechselBringtKeineZeileZurueck() async throws {
            try await restoring {
                let bed = try FavoriteBed()
                try bed.favorite("11", key: bed.key)
                try bed.favorite("12", key: bed.key)
                let outcome = try await bed.tap(.off, stream: "11")
                #expect(outcome == .applied)
                #expect(try bed.anchors().isEmpty, "alle Fassungen verloren ihre Zeile")
                let removed = try bed.snapshot()
                let repository = ChannelCacheRepository.make(modelContainer: bed.container)
                for enabled in [false, true, false] {
                    TitleGroupingUserSetting.setEnabled(enabled)
                    let listing = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                        try await repository.favoriteTitleListing(
                            kind: .vod, sourceID: bed.source, locks: .off, mode: TitleListMode.current(defaults: .standard)
                        )
                    }
                    #expect(listing.entries.isEmpty, "Schalter \(enabled): die Liste zeigt nichts")
                    #expect(try bed.snapshot() == removed, "Schalter \(enabled): nichts wurde geschrieben")
                }
            }
        }

        // MARK: - Wechsel-Epoche

        /// Die Epoche zählt nur beim Schreiben eines **anderen** Wertes: gleicher Wert, Lesen und die Vorgabe zählen nicht.
        @Test func epocheZaehltNurGeschriebeneWechsel() async throws {
            try await restoring {
                let start = TitleGroupingUserSetting.generation
                TitleGroupingUserSetting.setEnabled(true)
                #expect(TitleGroupingUserSetting.generation == start, "gleicher Wert zählt nicht")
                TitleGroupingUserSetting.setEnabled(false)
                #expect(TitleGroupingUserSetting.generation == start + 1)
                TitleGroupingUserSetting.reset()
                #expect(TitleGroupingUserSetting.generation == start + 2, "zurück zur Vorgabe „an“ ist ein Wechsel")
                TitleGroupingUserSetting.reset()
                #expect(TitleGroupingUserSetting.generation == start + 2, "Löschen ohne Wirkung zählt nicht")
            }
        }

        /// Halternaht: Eine Lesung, die „aus“ erfasste, wird erst nach „an“ und nach dem Erfassen der neuen Epoche eingetragen. Sie darf
        /// die Epoche nicht ändern (Lesen hat keine Nebenwirkung); ein Ticket der neuen Epoche wird angenommen.
        @Test func verspaeteteLesungAendertDieEpocheNicht() async throws {
            try await restoring {
                TitleGroupingUserSetting.setEnabled(false)
                let staleRead = TitleGroupingUserSetting.isEnabled()
                TitleGroupingUserSetting.setEnabled(true)
                let bed = try FavoriteBed()
                let ticket = await bed.run { bed.ticket(.on, stream: "11") }
                let captured = TitleGroupingUserSetting.generation
                // Die alte Lesung landet jetzt: weitere Lesungen, auch von „aus“ Erfasstes, ändern nichts.
                #expect(staleRead == false)
                _ = TitleGroupingUserSetting.isEnabled()
                #expect(TitleGroupingUserSetting.generation == captured)
                let outcome = try await bed.set(ticket)
                #expect(outcome == .applied, "das frische Ticket bleibt gültig")
            }
        }
    }
}
#endif
