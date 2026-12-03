import Foundation

/// Namaz kılmanın mekruh olduğu üç vakit.
public enum KerahatKind: CaseIterable {
    /// Güneş doğduktan sonra, yükselene kadar.
    case sunrise
    /// Güneş tepedeyken (istiva), öğle vaktine kadar.
    case zenith
    /// Güneş batmadan önce, akşam vaktine kadar.
    case sunset

    public var title: String {
        switch self {
        case .sunrise: return "Güneşin doğuşu"
        case .zenith: return "İstiva"
        case .sunset: return "Güneşin batışı"
        }
    }
}

public struct KerahatWindow: Equatable {
    public let kind: KerahatKind
    public let start: Date
    public let end: Date

    public func contains(_ date: Date) -> Bool { date >= start && date < end }
}

extension Schedule {
    public static let defaultKerahatMinutes = 45

    /// Verilen günün kerahat aralıkları. Süre 0 ise kerahat uyarısı kapalıdır.
    /// Güneş vaktinden sonraki, öğle ve akşam vaktinden önceki `minutes` dakika sayılır.
    public func kerahatWindows(on day: DayTimes, minutes: Int) -> [KerahatWindow] {
        guard minutes > 0 else { return [] }
        let span = TimeInterval(minutes * 60)
        var windows: [KerahatWindow] = []
        if let gunes = moment(of: .gunes, on: day) {
            windows.append(KerahatWindow(kind: .sunrise, start: gunes, end: gunes + span))
        }
        if let ogle = moment(of: .ogle, on: day) {
            windows.append(KerahatWindow(kind: .zenith, start: ogle - span, end: ogle))
        }
        if let aksam = moment(of: .aksam, on: day) {
            windows.append(KerahatWindow(kind: .sunset, start: aksam - span, end: aksam))
        }
        return windows
    }

    /// Eldeki bütün günlerin kerahat aralıkları, zaman sırasıyla.
    public func allKerahatWindows(minutes: Int) -> [KerahatWindow] {
        days.values.flatMap { kerahatWindows(on: $0, minutes: minutes) }
            .sorted { $0.start < $1.start }
    }

    /// Şu an içinde bulunulan kerahat aralığı.
    public func kerahat(at now: Date, minutes: Int) -> KerahatWindow? {
        allKerahatWindows(minutes: minutes).first { $0.contains(now) }
    }

    /// Kerahat durumunun değişeceği ilk an (bir aralığın başı ya da sonu).
    public func nextKerahatChange(after now: Date, minutes: Int) -> Date? {
        allKerahatWindows(minutes: minutes)
            .flatMap { [$0.start, $0.end] }
            .filter { $0 > now }
            .min()
    }
}

/// "SS:dd" saatini yönelme ekiyle yazar: 08:21'e, 12:30'a, 17:50'ye, 13:00'e.
/// Ek, saatin okunuşundaki son sayıya göre seçilir; dakika 00 ise saat okunur.
public func timeWithDative(_ time: String) -> String {
    let parts = time.split(separator: ":").compactMap { Int($0) }
    guard parts.count == 2 else { return time }
    let number = parts[1] == 0 ? parts[0] : parts[1]
    let units = ["'a", "'e", "'ye", "'e", "'e", "'e", "'ya", "'ye", "'e", "'a"]  // sıfır, bir … dokuz
    let tens = ["", "'a", "'ye", "'a", "'a", "'ye"]  // on, yirmi, otuz, kırk, elli
    let suffix = number % 10 != 0 || number == 0 ? units[number % 10] : tens[number / 10]
    return time + suffix
}
