import Foundation

/// Eine Menüauswahl gehört genau einem Löschversuch, auch bei erneutem Entfernen derselben Karte.
public struct RemovalFocus: Sendable, Equatable {
    private enum State: Sendable, Equatable {
        case idle
        case removing(id: String, token: UUID)
        case focusing(target: String)
    }

    private var state: State = .idle

    public init() {}

    public mutating func begin(_ id: String) -> UUID {
        let token = UUID()
        state = .removing(id: id, token: token)
        return token
    }

    public mutating func failed(_ token: UUID) {
        if case .removing(_, token) = state { state = .idle }
    }

    public mutating func focusChanged(_ current: String?) {
        guard let current else { return }
        switch state {
        case .idle: break
        case .removing(let id, _) where current != id: state = .idle
        case .focusing(let target) where current != target: state = .idle
        case .removing, .focusing: break
        }
    }

    public mutating func neighbour(from old: [String], to new: [String], focused: String?) -> String? {
        focusChanged(focused)
        switch state {
        case .idle:
            return nil
        case .focusing(let target):
            if !new.contains(target) { state = .idle }
            return nil
        case .removing(let id, _):
            guard !new.contains(id) else { return nil }
            guard let index = old.firstIndex(of: id) else {
                state = .idle
                return nil
            }
            let remaining = Set(new)
            guard let target = old.dropFirst(index + 1).first(where: remaining.contains)
                ?? old.prefix(index).last(where: remaining.contains) else {
                state = .idle
                return nil
            }
            state = .focusing(target: target)
            return target
        }
    }

    public var isFocusing: Bool {
        if case .focusing = state { return true }
        return false
    }

    /// Verbraucht das vorgemerkte Fokusziel genau einmal, falls der Fokus beim Nachrücken verloren ging.
    public mutating func consumePendingTarget(focused: String?) -> String? {
        focusChanged(focused)
        guard case .focusing(let target) = state else { return nil }
        state = .idle
        guard focused == nil else { return nil }
        return target
    }
}
