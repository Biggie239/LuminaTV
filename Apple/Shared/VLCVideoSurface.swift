import SwiftUI
import IPTVPlayback
import VLCKit

/// UIKit-Brücke für die VLC-Zeichenfläche. Bounds-Änderungen gehen direkt an die Engine; auf
/// tvOS empfängt dieselbe native Fläche die Remote erst NACH dem Auto-Hide der Controls.
private final class VLCDrawableView: UIView {
    var onBoundsChange: (() -> Void)?

    #if os(tvOS)
    var isRemoteInputActive = false {
        didSet {
            isUserInteractionEnabled = isRemoteInputActive
            guard oldValue != isRemoteInputActive else { return }
            setNeedsFocusUpdate()
            superview?.setNeedsFocusUpdate()
            superview?.updateFocusIfNeeded()
        }
    }
    var onRemoteSelect: (() -> Void)?

    override var canBecomeFocused: Bool { isRemoteInputActive }

    override init(frame: CGRect) {
        super.init(frame: frame)
        installRemoteGestures()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installRemoteGestures()
    }

    /// Die Fläche übernimmt den GANZEN Klick (Beginn, Änderung, Ende, Abbruch), nicht nur sein Ende —
    /// UIKit verlangt: Wer eine dieser Methoden ohne `super` überschreibt, überschreibt alle. Vorher
    /// lief der Beginn per `super` weiter, das Ende nie. Die eigentliche Ursache von B-942 war das
    /// nicht (siehe `takingRemoteFocus()`: Fokus blieb beim Ausblenden an der versteckten Bedienung).
    /// Ob ein Klick der Fläche gehört, entscheidet allein sein Beginn; Änderung, Ende und Abbruch
    /// folgen dieser Entscheidung, damit kein Klick halb hier und halb im Host landet.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isRemoteInputActive, presses.contains(where: { $0.type == .select }) else {
            super.pressesBegan(presses, with: event)
            return
        }
        selectPressBegan = true
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard ownsSelect(presses) else {
            super.pressesChanged(presses, with: event)
            return
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard ownsSelect(presses) else {
            super.pressesEnded(presses, with: event)
            return
        }
        selectPressBegan = false
        if isRemoteInputActive { onRemoteSelect?() }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard ownsSelect(presses) else {
            super.pressesCancelled(presses, with: event)
            return
        }
        selectPressBegan = false
    }

    /// Ein auf der aktiven Fläche begonnener Klick, dessen Ende noch aussteht.
    private var selectPressBegan = false

    private func ownsSelect(_ presses: Set<UIPress>) -> Bool {
        selectPressBegan && presses.contains(where: { $0.type == .select })
    }

    private func installRemoteGestures() {
        let gesture = UISwipeGestureRecognizer(target: self, action: #selector(handleRemoteSwipe(_:)))
        gesture.direction = .down
        addGestureRecognizer(gesture)
    }

    @objc private func handleRemoteSwipe(_ gesture: UISwipeGestureRecognizer) {
        guard isRemoteInputActive else { return }
        onRemoteSelect?()
    }
    #endif

    /// VLCs Bildebene setzt ihren Rahmen beim Anhängen genau einmal und trägt keine
    /// Autoresizing-Maske. Wandert diese Fläche beim Falten des Duos in einen größeren oder
    /// kleineren Rahmen, bliebe VLC sonst auf der alten Größe stehen (B-815). Erst die
    /// Größenänderung löst VLCs `layoutSubviews` und damit den Neuaufbau des GL-Puffers aus.
    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        subview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        subview.frame = bounds
        // B-891 PR 3b: Legt VLC beim Anschluss eine neue Bildebene an, bleibt das Standbild darüber,
        // bis das erste neue Bild da ist. Ohne Standbild (außerhalb des Archivs) ändert sich nichts.
        guard !(subview is VLCFreezeFrameView) else { return }
        for case let freezeFrame as VLCFreezeFrameView in subviews {
            bringSubviewToFront(freezeFrame)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onBoundsChange?()
    }
}

/// B-891 PR 3b (Plan 13): Standbild des letzten Archiv-Bildes über der Zeichenfläche, bis der
/// nächste Abschnitt sein erstes Bild zeigt — Träger einer UIKit-Momentaufnahme der Fläche.
/// Reines Bild: keine Bedienung, kein Fokus, für VoiceOver unsichtbar; die schwarze Fläche
/// darunter bleibt in Hell und Dunkel gleich.
final class VLCFreezeFrameView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        backgroundColor = .clear
    }

    /// Ersetzt die gezeigte Momentaufnahme.
    func show(_ snapshot: UIView) {
        subviews.forEach { $0.removeFromSuperview() }
        snapshot.frame = bounds
        snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        snapshot.isUserInteractionEnabled = false
        addSubview(snapshot)
    }

    #if os(tvOS)
    override var canBecomeFocused: Bool { false }
    #endif
}

/// B-891 PR 3c (Plan 11.3): Trägeransicht eines Archiv-Players in der einen Zeichenfläche. Jeder
/// Player zeichnet in seine eigene; die Fläche selbst bleibt die eine für SwiftUI und auf tvOS die
/// Fokusfläche (Plan 12.8). Nicht bedienbar, nicht fokussierbar, für VoiceOver unsichtbar, und
/// dieselbe Größenregel wie `VLCDrawableView.didAddSubview` (B-815).
final class VLCArchiveCarrierView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        subview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        subview.frame = bounds
    }

    #if os(tvOS)
    override var canBecomeFocused: Bool { false }
    #endif
}

struct VLCVideoSurface: UIViewRepresentable {
    let engine: VLCPlaybackEngine
    let isRemoteInputActive: Bool
    let onRemoteSelect: () -> Void

    init(
        engine: VLCPlaybackEngine,
        isRemoteInputActive: Bool = false,
        onRemoteSelect: @escaping () -> Void = {}
    ) {
        self.engine = engine
        self.isRemoteInputActive = isRemoteInputActive
        self.onRemoteSelect = onRemoteSelect
    }

    @MainActor final class Coordinator {
        private weak var attachedEngine: VLCPlaybackEngine?
        private weak var attachedDrawable: UIView?

        /// Nur bei neuem Engine- oder Drawable-Objekt anbinden — Bounds-Änderungen (Falten,
        /// Rotation, Split View) dürfen denselben Player nicht neu verdrahten (B-815).
        func attach(_ engine: VLCPlaybackEngine, to drawable: UIView) {
            if attachedEngine === engine, attachedDrawable === drawable { return }
            engine.attach(drawable: drawable)
            attachedEngine = engine
            attachedDrawable = drawable
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// SwiftUI bekommt nur einen austauschbaren Rahmen. Die Zeichenfläche selbst gehört der
    /// Engine und wandert beim Neuaufbau in den neuen Rahmen (B-815, Duo-Falte).
    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .black
        #if os(iOS)
        host.isUserInteractionEnabled = false
        #endif
        let canvas = canvas()
        embed(canvas, in: host)
        #if os(tvOS)
        configureRemoteInput(on: canvas)
        #endif
        canvas.onBoundsChange = { [weak engine] in engine?.applyVideoGravity() }
        context.coordinator.attach(engine, to: canvas)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let canvas = canvas()
        // Nur einen verwaisten Rahmen neu befüllen: Leben kurz zwei Rahmen nebeneinander, hat
        // der zuletzt gebaute die Fläche — der alte darf sie nicht zurückholen.
        if canvas.superview == nil { embed(canvas, in: uiView) }
        #if os(tvOS)
        configureRemoteInput(on: canvas)
        #endif
        canvas.onBoundsChange = { [weak engine] in engine?.applyVideoGravity() }
        context.coordinator.attach(engine, to: canvas)
    }

    private func canvas() -> VLCDrawableView {
        if let existing = engine.surfaceCanvas as? VLCDrawableView { return existing }
        let canvas = VLCDrawableView()
        canvas.backgroundColor = .black
        #if os(iOS)
        canvas.isUserInteractionEnabled = false
        #endif
        engine.surfaceCanvas = canvas
        return canvas
    }

    private func embed(_ canvas: UIView, in host: UIView) {
        guard canvas.superview !== host else { return }
        canvas.removeFromSuperview()
        canvas.frame = host.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(canvas)
    }

    #if os(tvOS)
    private func configureRemoteInput(on drawable: VLCDrawableView) {
        drawable.onRemoteSelect = onRemoteSelect
        drawable.isRemoteInputActive = isRemoteInputActive
    }
    #endif
}

#if os(tvOS)
extension VLCVideoSurface {
    /// B-942: Die Bildfläche fordert den Fokus selbst an, sobald sie die Fernbedienung übernimmt (Bedienung ausgeblendet).
    /// Jede Stelle mit dieser Fläche unter der Bedienung braucht das.
    func takingRemoteFocus() -> some View {
        modifier(VLCSurfaceFocus(isActive: isRemoteInputActive))
    }
}

/// **Anfordern statt freigeben.** Der Player liegt in einem `fullScreenCover`. Dort bleibt der Fokus nach
/// `focusedElement = nil` an der ausgeblendeten, gesperrten Spulleiste hängen (im Wurzelfenster nicht); der Klick landet
/// dann im gesperrten Element. Ein Anstoß über UIKit (`setNeedsFocusUpdate`, `requestFocusUpdate(to:)`) wirkt nicht, weil
/// der Fokus außerhalb der Bildfläche liegt. Das ausdrückliche SwiftUI-Fokusziel bewegt ihn in beiden Fällen.
private struct VLCSurfaceFocus: ViewModifier {
    let isActive: Bool
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            // `initial`: Beim Senderwechsel mit ausgeblendeter Bedienung entsteht die Fläche bereits aktiv neu.
            .onChange(of: isActive, initial: true) { _, active in
                if active { isFocused = true }
            }
    }
}
#endif

// MARK: - Zeichenfläche der Engine (B-891 PR 3c)

extension VLCPlaybackEngine {
    /// Ordnet die Trägeransichten in der einen Zeichenfläche: B (versteckt) unten, darüber der aktive
    /// Player, darüber bis zum ersten Bild von B der abgelöste A; ganz oben das Standbild.
    func arrangeArchiveCarriers() {
        guard let canvas = drawable else { return }
        let ordered = [archiveStandby.standby?.carrier, archiveStandby.activeCarrier, archiveStandby.retiree?.carrier]
        for carrier in ordered.compactMap({ $0 }) {
            if carrier.superview !== canvas {
                carrier.removeFromSuperview()
                carrier.frame = canvas.bounds
                canvas.addSubview(carrier)
            }
            canvas.bringSubviewToFront(carrier)
        }
        if let freezeFrame = archiveFreezeFrame.view { canvas.bringSubviewToFront(freezeFrame) }
    }

    /// `attach(drawable:)` im Archiv: Kein Player wird umgehängt, nur die Trägeransichten wandern.
    /// - Returns: `false` außerhalb des Archivs (der gewohnte Weg gilt).
    func attachArchiveCarriers(to view: UIView) -> Bool {
        guard archiveStandby.activeCarrier != nil else { return false }
        drawable = view
        arrangeArchiveCarriers()
        applyVideoGravity()
        return true
    }

    /// Bildformat (B-470) für genau einen Player: Crop für Füllen, `videoAspectRatio` für feste
    /// Ratios/Strecken. `scaleFactor` bleibt 0 — absolute Pixel-Skalierung (PR #99) erzeugte am
    /// Gerät ein Mini-Bild.
    func applyVideoGravity(on target: VLCMediaPlayer) {
        target.scaleFactor = 0
        // 4.x: Der Zuschnitt ist ein Zahlenpaar (`setCropRatio`), das Seitenverhältnis ein Text, und
        // `videoCropGeometry` gibt es nicht mehr. Nach einem Zuschnitt liest `videoAspectRatio` `nil`
        // (D0b Punkt 13). Einen Zuschnitt zurücknehmen heißt 0:0 (libvlc: „kein Zuschnitt“).
        switch videoGravity {
        case .fit:
            target.setCropRatioWithNumerator(0, denominator: 0)
            target.videoAspectRatio = nil
        case .fill:
            target.videoAspectRatio = nil
            guard let bounds = drawable?.bounds.size,
                  let crop = VideoCropGeometry.cropRatio(for: bounds) else { return }
            target.setCropRatioWithNumerator(crop.numerator, denominator: crop.denominator)
        case .ratio16to9, .ratio4to3, .ratio21to9:
            target.setCropRatioWithNumerator(0, denominator: 0)
            target.videoAspectRatio = videoGravity.fixedAspectRatioString
        case .stretch:
            target.setCropRatioWithNumerator(0, denominator: 0)
            guard let bounds = drawable?.bounds.size,
                  let aspect = VideoCropGeometry.cropString(for: bounds) else { return }
            target.videoAspectRatio = aspect
        }
    }
}
