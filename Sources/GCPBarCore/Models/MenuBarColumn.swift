import Foundation

public struct MenuBarColumn: Equatable, Sendable {
    public let label: String
    public let value: String

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    static func spend(_ amount: Double, currency: String, estimate: Bool = false) -> MenuBarColumn? {
        guard amount.isFinite, amount > 0.005 else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        let label = estimate ? "~$" : formatter.currencySymbol ?? currency
        guard amount.rounded() >= 1 else { return MenuBarColumn(label, "<1") }

        let suffixes = ["", "k", "M", "B", "T"]
        var scaled = amount
        var index = 0
        while scaled.rounded() >= 1000 && index < suffixes.count - 1 {
            scaled /= 1000
            index += 1
        }
        let format = index > 0 && scaled < 10 ? "%.1f" : "%.0f"
        var digits = String(format: format, locale: Locale(identifier: "en_US_POSIX"), scaled)
        if digits.hasSuffix(".0") { digits.removeLast(2) }
        return MenuBarColumn(label, digits + suffixes[index])
    }
}
