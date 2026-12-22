import Foundation

/// Wann eine gespeicherte MDBList-Wertung noch gilt (B-909, Plan Abschnitt 5). Reine Funktion.
///
/// - 7 Tage Standard.
/// - 1 Tag, wenn das Erscheinungsjahr des Titels das laufende Jahr ist (Wertungen neuer Titel ändern sich stark).
/// - 3 Tage für den Merker „bei MDBList unbekannt“ (neue Titel kommen nach; ein `404` kostet einen Abruf).
///
/// Frisch heißt **jünger als** die Frist. Ein `fetchedAt` in der Zukunft (Uhr zurückgestellt) ist
/// **nicht** frisch — sonst bliebe ein Eintrag bis zur Gegenwart des falschen Zeitstempels ewig gültig.
public enum MDBListFreshness {
    public static let standardMaxAge: TimeInterval = 7 * 24 * 60 * 60
    public static let currentYearMaxAge: TimeInterval = 24 * 60 * 60
    public static let unknownMaxAge: TimeInterval = 3 * 24 * 60 * 60

    /// - Parameters:
    ///   - releaseYear: Erscheinungsjahr des Titels; `nil` heißt 7 Tage.
    ///   - calendar: bestimmt das „laufende Jahr“; Vorgabe: Gregorianisch in der Ortszeit des Geräts.
    public static func isFresh(
        fetchedAt: Date,
        isUnknown: Bool,
        releaseYear: Int?,
        now: Date = Date(),
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        guard age >= 0 else { return false }
        return age < maxAge(isUnknown: isUnknown, releaseYear: releaseYear, now: now, calendar: calendar)
    }

    static func maxAge(isUnknown: Bool, releaseYear: Int?, now: Date, calendar: Calendar) -> TimeInterval {
        if isUnknown { return unknownMaxAge }
        if let releaseYear, releaseYear == calendar.component(.year, from: now) { return currentYearMaxAge }
        return standardMaxAge
    }
}
