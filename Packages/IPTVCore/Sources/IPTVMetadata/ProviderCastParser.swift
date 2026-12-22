import Foundation

/// Converts the common provider cast string into the same display model used for catalog credits.
public enum ProviderCastParser {
    public static func members(from value: String?) -> [CastMember] {
        guard let value else { return [] }
        return value
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { CastMember(name: $0, character: nil, profileURL: nil) }
    }
}
