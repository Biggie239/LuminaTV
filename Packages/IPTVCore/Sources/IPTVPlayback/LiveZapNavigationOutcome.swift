import Foundation

extension LiveZapNavigationSession {
    public struct Selection: Sendable, Equatable {
        public let generation: Int
        public let commandSerial: Int
        public let requestID: UUID?
        public let element: Element
        public let rawIndex: Int
        public let window: LiveZapWindow<Element>
    }

    public enum NavigationOutcome: Sendable, Equatable {
        case newSelection(Selection)
        case returnToCommitted(commandSerial: Int, requestID: UUID?)
        case noMovement(commandSerial: Int, requestID: UUID?)

        public var commandSerial: Int {
            switch self {
            case .newSelection(let selection): selection.commandSerial
            case .returnToCommitted(let serial, _), .noMovement(let serial, _): serial
            }
        }

        public var requestID: UUID? {
            switch self {
            case .newSelection(let selection): selection.requestID
            case .returnToCommitted(_, let requestID), .noMovement(_, let requestID): requestID
            }
        }
    }
}
