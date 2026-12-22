import SwiftUI

// B-533④ Task 3: aus `PlayerScreen.swift` in eine eigene Datei ausgelagert (SwiftLint
// `file_length`-Schwelle — reine Verschiebung, kein Verhaltensunterschied). Der Modifier gehört
// inhaltlich nicht zur Player-Zustandsmaschine, sondern wird von den Detail-/Home-Screens genutzt,
// die den Start-Wahl-Dialog VOR dem Öffnen von `PlayerScreen` zeigen (`DetailPlayButton`,
// `SeriesEpisodeRow`, `HomeScreen`, `TVHomeHeroStage`, `TVSeriesEpisodeRow`).
extension View {
    /// Einheitlicher nativer Startdialog für Film- und Episoden-CTAs. Der Modifier sitzt direkt
    /// am auslösenden Button, damit SwiftUI die Präsentation der richtigen Quelle zuordnen kann.
    func playbackStartConfirmation(
        isPresented: Binding<Bool>,
        onContinue: @escaping () -> Void,
        onRestart: @escaping () -> Void
    ) -> some View {
        confirmationDialog(
            "Wiedergabe fortsetzen?",
            isPresented: isPresented,
            titleVisibility: .visible
        ) {
            Button("Fortsetzen", action: onContinue)
            Button("Neu beginnen", action: onRestart)
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Möchtest du an der letzten Stelle fortsetzen oder von vorn beginnen?")
        }
    }
}
