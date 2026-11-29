import Foundation

/// The player's own adjustments: subtitle and audio delay, speed. For this viewing only: nothing
/// is saved. The delays are the file's (another episode starts at 0); the speed stays until the
/// player closes.
enum PlayerTuning {
    static let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    /// «٠٫٥×», «١٫٢٥×»; 1 is «عادية».
    static func speedTitle(_ speed: Double) -> String {
        speed == 1 ? "عادية" : number(speed) + "×"
    }

    /// Signed, to a tenth of a second: «+٠٫٥ ث», «٠ ث». Isolated, so the sign stays on its side.
    static func delayTitle(_ seconds: Double) -> String {
        let sign = seconds > 0.04 ? "+" : (seconds < -0.04 ? "-" : "")
        return "\u{2066}" + sign + number(abs(seconds)) + "\u{2069} ث"
    }

    private static func number(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return ArabicFormat.digits(text.replacingOccurrences(of: ".", with: "٫"))
    }

    /// The buttons of a delay section, smallest step first.
    struct Step: Identifiable, Hashable {
        let title: String
        /// nil: back to 0.
        let by: Double?
        var id: String { title }
    }

    static func steps(current: Double) -> [Step] {
        let moves = [Step(title: "تأخير ٠٫١ ث", by: 0.1), Step(title: "تأخير ٠٫٥ ث", by: 0.5),
                     Step(title: "تقديم ٠٫١ ث", by: -0.1), Step(title: "تقديم ٠٫٥ ث", by: -0.5)]
        // Always there (a row that disappears would take the remote's focus with it).
        return moves + [Step(title: "بدون تأخير", by: nil)]
    }

    /// The nearest tenth within ±60 s.
    static func moved(_ value: Double, by step: Double?) -> Double {
        guard let step else { return 0 }
        return min(60, max(-60, ((value + step) * 10).rounded() / 10))
    }
}
