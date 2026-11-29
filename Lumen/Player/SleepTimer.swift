import Foundation

/// «مؤقّت النوم»: pauses after a while, or stops at the end of what's playing. For this viewing
/// only: off each time the player opens.
enum SleepTimer: Equatable, Hashable {
    case off
    case minutes(Int)
    case endOfItem

    static func options(isEpisode: Bool) -> [(timer: SleepTimer, title: String)] {
        [(.off, "بدون"), (.minutes(15), "١٥ دقيقة"), (.minutes(30), "٣٠ دقيقة"), (.minutes(45), "٤٥ دقيقة"),
         (.minutes(60), "ساعة"), (.minutes(90), "ساعة ونص"), (.endOfItem, isEpisode ? "نهاية الحلقة" : "نهاية الفيلم")]
    }
}
