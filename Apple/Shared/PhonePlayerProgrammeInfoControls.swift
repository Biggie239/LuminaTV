#if os(iOS)
import IPTVEPG
import IPTVPlayerSession
import SwiftUI

// B-890: Anbindung des Sendungsblatts (`PhoneProgrammeInfoSheet`) an `VLCPlayerControls` — Öffnen,
// Schließen und der Layer. Muster `PhonePlayerTrackSheetControls.swift`; das Blatt selbst kennt
// weder Engine noch Auto-Hide-Timer.
extension VLCPlayerControls {
    /// Die laufende und die folgende Sendung des spielenden Live-Senders — dieselbe Quelle wie die
    /// EPG-Zeile im Overlay (`PhonePlayerOverlay.liveNowNext`): Gruppenstart über den Zap-Controller,
    /// sonst über den direkten Live-EPG-Speicher.
    private var programmeInfoNowNext: NowNext? {
        if let zapController { return zapController.currentNowNext }
        guard let lookup = item.epgChannelLookup else { return nil }
        return liveEPGStore?.entry(for: lookup)
    }

    /// Das Blatt gilt nur, solange es eine laufende Sendung zu zeigen gibt: Verschwindet sie
    /// (Lücke, Senderwechsel ohne Programm), ist das Blatt zu — und das Ausblenden läuft wieder.
    var isProgrammeInfoShown: Bool {
        isProgrammeInfoOpen && item.kind == .live && programmeInfoNowNext?.now != nil
    }

    func openProgrammeInfo() {
        bump()
        withAnimation(trackSheetAnimation) { isProgrammeInfoOpen = true }
    }

    private func closeProgrammeInfo() {
        bump()
        withAnimation(trackSheetAnimation) { isProgrammeInfoOpen = false }
    }

    @ViewBuilder
    var programmeInfoLayer: some View {
        if isProgrammeInfoShown, let now = programmeInfoNowNext?.now {
            ZStack(alignment: .trailing) {
                // Tap außerhalb schließt — wie bei den anderen Blättern; der Layer existiert nur offen.
                Color.clear
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .onTapGesture(perform: closeProgrammeInfo)
                    .accessibilityHidden(true)

                // Name, Adresse und Logo-Schlüssel kommen vom selben Sender: Gibt es einen Zapp-Sender,
                // gilt er ganz — auch ohne Logo-Adresse (B-904 PR 3).
                let channel = zapController?.currentChannel
                PhoneProgrammeInfoSheet(
                    channelName: channel?.name ?? item.title,
                    logoURL: channel.map(\.logoURL) ?? (context?.posterURL ?? item.logoURL),
                    epgIcon: item.epgIconKey(preferring: channel),
                    programme: now,
                    next: programmeInfoNowNext?.next,
                    onClose: closeProgrammeInfo
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }
}
#endif
