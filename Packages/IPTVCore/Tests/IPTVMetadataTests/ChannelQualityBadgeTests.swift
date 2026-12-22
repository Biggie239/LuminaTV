import Testing
import IPTVMetadata

/// B-533 ② (Task 5, Spec 8d): Namens-Heuristik für den HD-Filter-Chip der LiveTV-Senderliste —
/// kein Metadaten-Feld vorhanden, daher rein textbasiert. Wortgrenzen-bewusst (Muster
/// `CategoryLanguageTaggerTests`): die Marke muss ein EIGENES Token sein, ein Teilstring-Treffer
/// inmitten eines anderen Worts zählt nicht.
@Suite struct ChannelQualityBadgeTests {
    // Positive Fälle (Task-Brief-Vorgabe): HD/FHD/UHD/4K als eigenständiges Token.
    @Test func positiveQualityTokens() {
        #expect(ChannelQualityBadge.isHD(name: "Das Erste HD"))
        #expect(ChannelQualityBadge.isHD(name: "RTL FHD"))
        #expect(ChannelQualityBadge.isHD(name: "Sky UHD"))
        #expect(ChannelQualityBadge.isHD(name: "ARD 4K"))
    }

    // Negative Fälle (Task-Brief-Vorgabe): Teilstring-Fehlalarm ausgeschlossen — "HDE" ist ein
    // eigenes, längeres Token als "HD"; "Kahd" enthält "hd" nur inmitten eines anderen Worts.
    @Test func negativeSubstringFalsePositives() {
        #expect(!ChannelQualityBadge.isHD(name: "HDE TV"))
        #expect(!ChannelQualityBadge.isHD(name: "Kahd"))
    }

    // Zusätzlicher Teilstring-Fall (4K als Infix statt Token) — dieselbe Klasse wie "Kahd".
    @Test func fourKInfixIsNoFalsePositive() {
        #expect(!ChannelQualityBadge.isHD(name: "4Kids"))
    }

    // Kein Qualitäts-Token vorhanden bzw. leerer Name.
    @Test func noTokenAndEmptyName() {
        #expect(!ChannelQualityBadge.isHD(name: "Das Erste"))
        #expect(!ChannelQualityBadge.isHD(name: ""))
    }

    // Randständige Klammern/Trenner lösen das Token trotzdem (Muster
    // `CategoryLanguageTagger.strippingBoundSeparators`) — z. B. Anbieter-Schreibweisen wie
    // "Sky (UHD)" oder "Pro7-HD" ohne Leerzeichen vor der Marke.
    @Test func boundedPunctuationStillDetectsToken() {
        #expect(ChannelQualityBadge.isHD(name: "Sky (UHD)"))
        #expect(ChannelQualityBadge.isHD(name: "Pro7-HD"))
    }

    // Groß-/Kleinschreibung ist für die Heuristik irrelevant (Anbieter-Playlists sind uneinheitlich).
    @Test func caseInsensitiveMatch() {
        #expect(ChannelQualityBadge.isHD(name: "arte hd"))
    }

    // Anbieter hängen gelegentlich ein "+" an die Qualitätsmarke
    // ("RTL HD+", "ProSieben HD+", "Sky UHD+") — vorher blieb das Token "HD+"/"UHD+" (kein
    // Trenner) ≠ "HD"/"UHD", der HD-Filter ließ diese sichtbar-HD-Sender fälschlich aus.
    @Test func plusSuffixedQualityTokensStillMatch() {
        #expect(ChannelQualityBadge.isHD(name: "RTL HD+"))
        #expect(ChannelQualityBadge.isHD(name: "ProSieben HD+"))
        #expect(ChannelQualityBadge.isHD(name: "Sky UHD+"))
    }

    // Kein neuer Fehlalarm durch das "+"-Trennzeichen: "C+" (Canal+) bleibt kein Qualitäts-Tag —
    // "C" ist selbst kein Eintrag in `qualityTokens`.
    @Test func plusSeparatorDoesNotIntroduceFalsePositive() {
        #expect(!ChannelQualityBadge.isHD(name: "C+"))
    }
}
