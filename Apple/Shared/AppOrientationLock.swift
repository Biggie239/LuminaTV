#if os(iOS)
import UIKit

/// Soft-Portrait und Player-Querformat (B-815).
///
/// Ein normales iPhone bleibt bei der Hochformat-Politik, auch wenn das Querformat-Fenster
/// breit wird — sonst gälte es als iPad. Frei drehbar ist nur das iPad und das Duo-Innen-Display.
/// Das Duo gibt es nur im Simulator und ist an einer Division (Scharnier) zu erkennen, auch
/// wenn sie gerade inaktiv ist.
///
/// **B-802 (Geräteabnahme 2026-09-08):** Auf dem iPad lässt sich die Drehung aus dem Hochformat
/// nicht zuverlässig erzwingen. Der Schalter entfällt dort. Auf dem Duo bleibt er sichtbar,
/// auch bei geöffnetem Innen-Display. Die Zwangsdrehung selbst gilt nur bei compact und nie
/// während der Falte (B-779 / B-815). Player-Präsentation nutzt SwiftUIs `fullScreenCover`.
@MainActor
enum AppOrientationLock {
    private static var playerPresentationCount = 0

    /// Eine angeforderte, aber noch nicht mögliche Drehung ins Querformat (B-779, nur compact).
    private static var pendingLandscapeRequest = false
    /// Wir haben die Drehung selbst ausgelöst und dürfen sie bei der Falte zurücknehmen.
    private static var didForceLandscape = false
    /// Falte aktiv und der Querformat-Schalter war an: die Zwangsdrehung ruht. Die Maske bleibt
    /// unberührt — das Innen-Display folgt der Gerätelage (B-815).
    private static var foldSuppressesLandscape = false

    /// Ob der Player gerade Landscape in der Maske freigibt (compact-Fenster).
    static var allowsLandscapeWhilePlaying: Bool {
        playerPresentationCount > 0
    }

    /// Alias für bestehende Aufrufer — dieselbe Bedeutung wie `allowsLandscapeWhilePlaying`.
    static var allowsLandscapeOnPhone: Bool { allowsLandscapeWhilePlaying }

    static func beginPlayerPresentation() {
        playerPresentationCount += 1
        guard shouldAutoRotateToLandscape(
            isSettingEnabled: PlayerAutoRotateSetting.isEnabled,
            isSupportedDevice: supportsPlayerAutoRotate,
            isFoldActive: windowHasActiveFold()
        ) else {
            return
        }
        // Nur compact: Maske wechseln, UIKit abholen, dann drehen.
        requestLandscapeAfterMaskRefresh()
    }

    /// **Die Drehung wartet auf ein Ereignis, nicht auf eine Zeitspanne** — gemessen am iPhone am
    /// 2026-09-04 (B-779). UIKit prüft gegen den zwischengespeicherten Satz, bis es die neue
    /// Maske abgeholt hat.
    private static func requestLandscapeAfterMaskRefresh() {
        pendingLandscapeRequest = true
        markOrientationsNeedUpdate()
    }

    /// `AppOrientationDelegate` meldet hier jede Maske, die es an UIKit herausgibt.
    static func orientationMaskWasVended(_ mask: UIInterfaceOrientationMask) {
        if shouldRequestLandscapeNow(
            isPending: pendingLandscapeRequest,
            maskAllowsLandscape: mask.isSuperset(of: .landscape)
        ) {
            pendingLandscapeRequest = false
            Task { @MainActor in
                guard playerPresentationCount > 0 else { return }
                // Zwischen Maske und Drehung kann die Falte aktiv geworden sein.
                guard !windowHasActiveFold(), !foldSuppressesLandscape else { return }
                didForceLandscape = true
                requestGeometry(.landscape)
            }
        }
    }

    static func shouldRequestLandscapeNow(isPending: Bool, maskAllowsLandscape: Bool) -> Bool {
        isPending && maskAllowsLandscape
    }

    static func endPlayerPresentation() {
        playerPresentationCount = max(0, playerPresentationCount - 1)
        guard playerPresentationCount == 0 else { return }
        pendingLandscapeRequest = false
        didForceLandscape = false
        foldSuppressesLandscape = false
        guard usesCompactOrientationPolicy else { return }
        requestGeometry(.portrait)
    }

    private static func markOrientationsNeedUpdate() {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                guard let root = window.rootViewController else { continue }
                root.setNeedsUpdateOfSupportedInterfaceOrientations()
                var controller: UIViewController? = root
                while let presented = controller?.presentedViewController {
                    presented.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = presented
                }
            }
        }
    }

    /// Querformat-Schalter und Zwangsdrehung nur bei **compact**-Fenstern (B-815).
    static var supportsPlayerAutoRotate: Bool {
        usesCompactOrientationPolicy
    }

    /// Nach Size-Class-/Pose-Wechsel Masken neu anbieten — ohne Player-Abbau (B-815).
    static func refreshOrientationMaskForTraitChange() {
        markOrientationsNeedUpdate()
    }

    /// Was die Falte an der Orientierung ändert, ohne UIKit anzufassen.
    enum FoldOrientationEffect: Equatable {
        case none
        /// Zwangsdrehung ruht. Kein Hochformat-Zwang: Halb offen wie ein Laptop gehalten meldet das
        /// Innen-Display Querformat — eine Hochformat-Maske drehte die Oberfläche quer zum Gerät
        /// (Duo-Simulator, 2026-09-22).
        case suspendLandscape
        /// Falte vorbei. Querformat nur, wenn der Schalter auf einem compact-Fenster gilt.
        case release(requestLandscape: Bool)
    }

    static func foldOrientationEffect(
        isFoldActive: Bool,
        isSettingEnabled: Bool,
        didForceLandscape: Bool,
        alreadySuppressingLandscape: Bool,
        canForceLandscape: Bool
    ) -> FoldOrientationEffect {
        if isFoldActive {
            guard !alreadySuppressingLandscape else { return .none }
            guard isSettingEnabled || didForceLandscape else { return .none }
            return .suspendLandscape
        }
        let requestLandscape = isSettingEnabled && canForceLandscape
        if alreadySuppressingLandscape || requestLandscape {
            return .release(requestLandscape: requestLandscape)
        }
        return .none
    }

    /// Teilweise Faltung (B-815): die Zwangsdrehung ins Querformat lässt die Hälfte leer.
    /// Solange die Falte aktiv ist, ruht sie; die Oberfläche folgt der Gerätelage. Beim
    /// Aufklappen gilt der Schalter wieder.
    static func playerFoldChanged(isFoldActive: Bool) {
        guard playerPresentationCount > 0 else { return }
        if isFoldActive {
            pendingLandscapeRequest = false
        }
        switch foldOrientationEffect(
            isFoldActive: isFoldActive,
            isSettingEnabled: PlayerAutoRotateSetting.isEnabled,
            didForceLandscape: didForceLandscape,
            alreadySuppressingLandscape: foldSuppressesLandscape,
            canForceLandscape: supportsPlayerAutoRotate
        ) {
        case .none:
            return
        case .suspendLandscape:
            foldSuppressesLandscape = true
            didForceLandscape = false
        case .release(let requestLandscape):
            foldSuppressesLandscape = false
            if requestLandscape {
                requestLandscapeAfterMaskRefresh()
            }
        }
    }

    /// Der Schalter bleibt auf dem iPhone und auf dem Duo sichtbar, auch innen (regular).
    /// Auf dem iPad entfällt er (B-802): dort lässt sich die Drehung nicht erzwingen.
    static func shouldShowAutoRotateSetting(idiom: UIUserInterfaceIdiom) -> Bool {
        idiom != .pad
    }

    static func shouldAutoRotateToLandscape(
        isSettingEnabled: Bool,
        isSupportedDevice: Bool,
        isFoldActive: Bool = false
    ) -> Bool {
        isSettingEnabled && isSupportedDevice && !isFoldActive
    }

    /// Aktive Division am Fenster — die teilweise Faltung. Vor iOS 27.1 gibt es das nicht.
    static func windowHasActiveFold() -> Bool {
        guard #available(iOS 27.1, *) else { return false }
        guard let view = firstWindowScene()?.keyWindow ?? firstWindowScene()?.windows.first else {
            return false
        }
        return view.reservedRegions(kind: .division).contains { $0.isActive }
    }

    /// Ob dieses Fenster die soft-Portrait-Politik braucht.
    ///
    /// Normales iPhone: immer, auch bei regular-Breite im Querformat. iPad und Duo folgen
    /// der Size-Class: regular frei, compact wie das iPhone.
    static func usesCompactOrientationPolicy(
        horizontalSizeClass: UIUserInterfaceSizeClass,
        idiom: UIUserInterfaceIdiom,
        isDuo: Bool = false
    ) -> Bool {
        if idiom == .phone, !isDuo { return true }
        switch horizontalSizeClass {
        case .regular:
            return false
        case .compact:
            return true
        case .unspecified:
            // Vor dem ersten Layout: Duo wie compact, iPad wie regular.
            return idiom != .pad
        @unknown default:
            return idiom != .pad
        }
    }

    /// Schalter an, Player offen, keine Falte: nur Querformat. Zurückdrehen ins Hochformat
    /// bleibt zu, bis der Player schließt (B-779, nur normales iPhone bzw. Duo-außen).
    static func shouldLockPlayerToLandscape(
        usesCompactPolicy: Bool,
        isPlayerPresented: Bool,
        isSettingEnabled: Bool,
        isFoldActive: Bool
    ) -> Bool {
        usesCompactPolicy && isPlayerPresented && isSettingEnabled && !isFoldActive
    }

    /// Maske für den UIKit-Callback — rein aus Politik und Player-Zustand.
    static func supportedOrientations(
        usesCompactPolicy: Bool,
        playerAllowsLandscape: Bool,
        locksToLandscape: Bool = false
    ) -> UIInterfaceOrientationMask {
        guard usesCompactPolicy else { return .all }
        guard playerAllowsLandscape else { return .portrait }
        return locksToLandscape ? .landscape : .allButUpsideDown
    }

    /// Duo ist ein iPhone mit Scharnier. Das iPad meldet ebenfalls Divisionen (geteilte
    /// Ansicht) und darf deshalb nicht als Duo gelten — sonst rutscht die Player-Steuerung
    /// in die Bildmitte.
    static func isDuoDevice(idiom: UIUserInterfaceIdiom, hasDivisionRegion: Bool) -> Bool {
        idiom == .phone && hasDivisionRegion
    }

    /// Duo nur, wenn das Fenster eine Division kennt — auch eine gerade inaktive.
    /// Ein normales iPhone hat keine. Ein iPad zählt nicht, auch wenn es Divisionen meldet.
    static func windowIsDuo(_ window: UIWindow?) -> Bool {
        guard #available(iOS 27.1, *), let window else { return false }
        let hasDivision = !window.reservedRegions(kind: .division, options: .includeInactive).isEmpty
        // B-818: Gerätetyp aus dem Fenster, nicht global — das Fenster ist ohnehin zur Hand.
        return isDuoDevice(
            idiom: window.traitCollection.userInterfaceIdiom,
            hasDivisionRegion: hasDivision
        )
    }

    static func currentWindowIsDuo() -> Bool {
        let scene = firstWindowScene()
        return windowIsDuo(scene?.keyWindow ?? scene?.windows.first)
    }

    private static var usesCompactOrientationPolicy: Bool {
        let idiom = UIDevice.current.userInterfaceIdiom
        let isDuo = currentWindowIsDuo()
        guard let traits = primaryTraitCollection() else {
            return usesCompactOrientationPolicy(
                horizontalSizeClass: .unspecified, idiom: idiom, isDuo: isDuo
            )
        }
        return usesCompactOrientationPolicy(
            horizontalSizeClass: traits.horizontalSizeClass,
            idiom: idiom,
            isDuo: isDuo
        )
    }

    private static func primaryTraitCollection() -> UITraitCollection? {
        if let scene = firstWindowScene() {
            if let key = scene.keyWindow {
                return key.traitCollection
            }
            if let first = scene.windows.first {
                return first.traitCollection
            }
            return scene.traitCollection
        }
        return nil
    }

    private static func firstWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private static func requestGeometry(_ orientations: UIInterfaceOrientationMask) {
        guard let scene = firstWindowScene() else { return }
        markOrientationsNeedUpdate()
        // `@Sendable`: UIKit ruft den Fehlerblock auf einer Hintergrund-Queue auf. Ohne das Attribut erbt der
        // Block die MainActor-Isolation dieses Typs, und Swift 6 bricht beim Prüfen der Isolation ab —
        // belegt als Absturz beim Wechsel in den Hintergrund mit laufendem Player (B-876 PR 9, Absturzbericht).
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations)) { @Sendable error in
            Log.orientation.error("Drehung abgelehnt: \(error.localizedDescription, privacy: .public)")
        }
        markOrientationsNeedUpdate()
    }
}
#endif
