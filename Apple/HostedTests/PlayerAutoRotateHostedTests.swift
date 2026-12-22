import Foundation
import Testing
import UIKit
@testable import IPTVPlayer_iOS

/// B-779 / B-815: Zusagen des Querformat-Schalters und der Size-Class-Orientierungspolitik.
///
/// Geprüft wird, was der Nutzer zugesagt bekommt — **ab Werk aus**. Ein normales iPhone bleibt
/// bei der Hochformat-Politik, auch im breiten Querformat. Frei drehbar sind iPad und Duo-innen.
@Suite struct PlayerAutoRotateHostedTests {
    /// Der Werkszustand darf kein geschriebener Wert sein: Ein unbelegter Schlüssel muss „aus"
    /// bedeuten, sonst hinge die Zusage an einem Erststart-Schreibvorgang, den es nicht gibt.
    @Test func anUnsetKeyReadsAsOff() {
        let suiteName = "b779-auto-rotate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        #expect(defaults.bool(forKey: PlayerAutoRotateSetting.key) == false)
    }

    @MainActor
    @Test func theSwitchOffMeansNoRotationEvenOnAPhone() {
        #expect(AppOrientationLock.shouldAutoRotateToLandscape(
            isSettingEnabled: false, isSupportedDevice: true
        ) == false)
    }

    @MainActor
    @Test func anUnsupportedDeviceNeverRotatesEvenWithTheSwitchOn() {
        #expect(AppOrientationLock.shouldAutoRotateToLandscape(
            isSettingEnabled: true, isSupportedDevice: false
        ) == false)
    }

    @MainActor
    @Test func theLandscapeSwitchStaysOnDuoAndHidesOnPad() {
        #expect(AppOrientationLock.shouldShowAutoRotateSetting(idiom: .phone))
        #expect(AppOrientationLock.shouldShowAutoRotateSetting(idiom: .pad) == false)
    }

    @MainActor
    @Test func anActiveFoldBlocksTheLandscapeForce() {
        #expect(AppOrientationLock.shouldAutoRotateToLandscape(
            isSettingEnabled: true, isSupportedDevice: true, isFoldActive: true
        ) == false)
    }

    @MainActor
    @Test func aFoldWithTheSwitchOnSuspendsLandscapeOnce() {
        #expect(AppOrientationLock.foldOrientationEffect(
            isFoldActive: true,
            isSettingEnabled: true,
            didForceLandscape: true,
            alreadySuppressingLandscape: false,
            canForceLandscape: true
        ) == .suspendLandscape)
        #expect(AppOrientationLock.foldOrientationEffect(
            isFoldActive: true,
            isSettingEnabled: true,
            didForceLandscape: false,
            alreadySuppressingLandscape: true,
            canForceLandscape: true
        ) == .none)
    }

    @MainActor
    @Test func aFoldWithTheSwitchOffChangesNothing() {
        #expect(AppOrientationLock.foldOrientationEffect(
            isFoldActive: true,
            isSettingEnabled: false,
            didForceLandscape: false,
            alreadySuppressingLandscape: false,
            canForceLandscape: true
        ) == .none)
    }

    /// B-815: Halb offen wie ein Laptop meldet das Duo-Innen-Display Querformat. Eine
    /// Hochformat-Maske drehte die Oberfläche quer zum Gerät — das offene Duo-Fenster bleibt frei.
    @MainActor
    @Test func anOpenDuoWindowWithThePlayerStaysFreeToRotate() {
        let mask = AppOrientationLock.supportedOrientations(
            usesCompactPolicy: false,
            playerAllowsLandscape: true,
            locksToLandscape: false
        )
        #expect(mask == .all)
    }

    @MainActor
    @Test func leavingTheFoldRestoresLandscapeOnlyOnACompactWindow() {
        #expect(AppOrientationLock.foldOrientationEffect(
            isFoldActive: false,
            isSettingEnabled: true,
            didForceLandscape: false,
            alreadySuppressingLandscape: true,
            canForceLandscape: true
        ) == .release(requestLandscape: true))
        #expect(AppOrientationLock.foldOrientationEffect(
            isFoldActive: false,
            isSettingEnabled: true,
            didForceLandscape: false,
            alreadySuppressingLandscape: true,
            canForceLandscape: false
        ) == .release(requestLandscape: false))
    }

    @MainActor
    @Test func aPhoneWithTheSwitchOnRotates() {
        #expect(AppOrientationLock.shouldAutoRotateToLandscape(
            isSettingEnabled: true, isSupportedDevice: true
        ))
    }

    /// Der eigentliche Fehlschlag der ersten iPhone-Fassung: Die Drehung ging raus, bevor UIKit
    /// die Querformat-Erlaubnis abgeholt hatte.
    @MainActor
    @Test func aPendingRotationWaitsUntilLandscapeIsActuallyAllowed() {
        #expect(AppOrientationLock.shouldRequestLandscapeNow(
            isPending: true, maskAllowsLandscape: false
        ) == false)
        #expect(AppOrientationLock.shouldRequestLandscapeNow(
            isPending: true, maskAllowsLandscape: true
        ))
    }

    @MainActor
    @Test func withoutAPendingRotationNothingHappens() {
        #expect(AppOrientationLock.shouldRequestLandscapeNow(
            isPending: false, maskAllowsLandscape: true
        ) == false)
    }

    // MARK: - B-815 Size-Class-Politik

    @MainActor
    @Test func aNormalPhoneKeepsPortraitPolicyWhenLandscapeMakesTheWidthRegular() {
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .regular, idiom: .phone, isDuo: false
        ))
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .regular, idiom: .pad
        ) == false)
    }

    @MainActor
    @Test func duoInnerDisplayIsFreeWhenTheWidthIsRegular() {
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .regular, idiom: .phone, isDuo: true
        ) == false)
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .compact, idiom: .phone, isDuo: true
        ))
    }

    @MainActor
    @Test func compactWidthUsesCompactOrientationPolicyOnPhoneAndPad() {
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .compact, idiom: .phone
        ))
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .compact, idiom: .pad
        ))
    }

    @MainActor
    @Test func unspecifiedSizeClassFallsBackToIdiom() {
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .unspecified, idiom: .phone
        ))
        #expect(AppOrientationLock.usesCompactOrientationPolicy(
            horizontalSizeClass: .unspecified, idiom: .pad
        ) == false)
    }

    @MainActor
    @Test func regularWindowsAllowAllOrientationsEvenWithoutPlayer() {
        let mask = AppOrientationLock.supportedOrientations(
            usesCompactPolicy: false,
            playerAllowsLandscape: false
        )
        #expect(mask == .all)
    }

    @MainActor
    @Test func compactWindowsStayPortraitUntilPlayerOpens() {
        let closed = AppOrientationLock.supportedOrientations(
            usesCompactPolicy: true,
            playerAllowsLandscape: false
        )
        let open = AppOrientationLock.supportedOrientations(
            usesCompactPolicy: true,
            playerAllowsLandscape: true
        )
        #expect(closed == .portrait)
        #expect(open == .allButUpsideDown)
    }

    @MainActor
    @Test func onlyAPhoneWithAHingeCountsAsDuo() {
        #expect(AppOrientationLock.isDuoDevice(idiom: .phone, hasDivisionRegion: true))
        #expect(AppOrientationLock.isDuoDevice(idiom: .phone, hasDivisionRegion: false) == false)
        #expect(AppOrientationLock.isDuoDevice(idiom: .pad, hasDivisionRegion: true) == false)
        // B-818: Der Wert kommt jetzt aus dem Fenster — ein noch unbestimmtes Fenster oder ein
        // Mac-Fenster darf trotz Division nicht als Duo gelten.
        #expect(AppOrientationLock.isDuoDevice(idiom: .unspecified, hasDivisionRegion: true) == false)
        #expect(AppOrientationLock.isDuoDevice(idiom: .mac, hasDivisionRegion: true) == false)
    }

    @MainActor
    @Test func theLandscapeSwitchLocksThePlayerUntilItCloses() {
        #expect(AppOrientationLock.shouldLockPlayerToLandscape(
            usesCompactPolicy: true,
            isPlayerPresented: true,
            isSettingEnabled: true,
            isFoldActive: false
        ))
        #expect(AppOrientationLock.shouldLockPlayerToLandscape(
            usesCompactPolicy: true,
            isPlayerPresented: true,
            isSettingEnabled: true,
            isFoldActive: true
        ) == false)
        let locked = AppOrientationLock.supportedOrientations(
            usesCompactPolicy: true,
            playerAllowsLandscape: true,
            locksToLandscape: true
        )
        #expect(locked == .landscape)
    }
}
