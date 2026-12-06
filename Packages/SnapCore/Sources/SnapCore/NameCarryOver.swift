import Foundation

public enum NameCarryOver {
    /// The name a failed send left on the LCD, laid over a fresh list of
    /// suggestions: selected where it already is, else put first. Nothing
    /// usable carried means the list stays as it is, index 0.
    public static func apply(_ carried: String?, to names: [String]) -> (names: [String], index: Int) {
        guard let name = carried?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return (names, 0)
        }
        if let i = names.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }) {
            return (names, i)
        }
        return ([name] + names, 0)
    }
}
