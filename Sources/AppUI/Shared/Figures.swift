import Foundation
import HelperCore

/// Numbers, sizes, times and lists as this language and this person write them. All of it is macOS's own, so nothing here is translated.
enum Figures {
    static var locale: Locale { Language.current.locale }

    static func number(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
    /// 0.385 is 39%.
    static func percent(_ share: Double, digits: Int = 0) -> String { share.formatted(.percent.precision(.fractionLength(digits)).rounded(rule: .toNearestOrAwayFromZero).locale(locale)) }
    static func list(_ names: [String]) -> String { Beside.names(names.formatted(.list(type: .and).locale(locale))) }
    /// K, M and B in every language: people who use agents count tokens so.
    static func tokens(_ n: Int) -> String {
        for (size, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where Double(n) >= size * 0.9995 { let v = Double(n) / size; return v.formatted(.number.precision(.fractionLength(0...(v < 9.95 ? 1 : 0))).locale(locale)) + unit }
        return number(n)
    }
    static func dollars(_ v: Double) -> String { v.formatted(.currency(code: "USD").presentation(.narrow).precision(.fractionLength(v < 9.995 && v != 0 ? 2 : 0)).locale(locale)) }

    // MARK: Sizes
    /// `fine`: one decimal below 100 GB, so 14.6 against a minimum of 15 does not read as 15. Otherwise one below 10.
    static func bytes(_ b: Double, fine: Bool = false) -> String {
        let g = b / 1e9, a = abs(g)
        return a >= 1000 ? size(g / 1000, .terabytes, 1) : a >= (fine ? 100 : 10) || (fine && g == g.rounded() && a >= 1) ? size(g, .gigabytes, 0) : a >= 1 ? size(g, .gigabytes, 1) : size(b / 1e6, .megabytes, 0)
    }
    static func bytes(_ b: Int64, fine: Bool = false) -> String { bytes(Double(b), fine: fine) }
    /// Memory, counted as macOS does: a Mac sold with 32 GB says 32, not 34. Never for a drive.
    static func memory(_ b: Int64) -> String {
        let g = Double(b) / 1_073_741_824; return g >= 1 ? size(g, .gigabytes, g == g.rounded() ? 0 : 1) : size(Double(max(1, b / 1_048_576)), .megabytes, 0)
    }
    static func size(_ v: Double, _ unit: UnitInformationStorage, _ digits: Int) -> String {
        Measurement(value: v, unit: unit).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits)).locale(locale)).locale(locale))
    }

    // MARK: Times
    static var date: Date.FormatStyle { Date.FormatStyle(locale: locale) }
    static func clock(_ d: Date) -> String { d.formatted(date.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits)) }
    static func day(_ d: Date, now: Date = Date()) -> String { d.formatted(Calendar.current.isDate(d, equalTo: now, toGranularity: .year) ? date.day().month(.abbreviated) : date.day().month(.abbreviated).year()) }
    static func weekday(_ d: Date) -> String { d.formatted(date.weekday(.abbreviated).day().month(.abbreviated)) }
    /// The time alone today, with the weekday up to a week away, beyond that with the date, and in another year with the year.
    static func when(_ d: Date, now: Date) -> String {
        let c = Calendar.current; if c.isDate(d, inSameDayAs: now) { return clock(d) }
        let days = abs(c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: d)).day ?? 99), t = date.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits)
        // A lone 月 reads as "month", so Japanese says which day it is in two signs: 月曜 02:25.
        if days <= 7, locale.language.languageCode == .japanese { return d.formatted(date.weekday(.abbreviated)) + "曜 " + clock(d) }
        return d.formatted(days <= 7 ? t.weekday(.abbreviated) : c.component(.year, from: d) == c.component(.year, from: now) ? t.day().month(.abbreviated) : t.day().month(.abbreviated).year())
    }
    /// The two biggest parts of a length of time. `spoken`: in whole words, for VoiceOver.
    static func span(_ s: TimeInterval, spoken: Bool = false) -> String {
        s < 60 ? say("Figures.underAMinute") : Beside.length(Duration.seconds((s / 60).rounded(.down) * 60).formatted(Duration.UnitsFormatStyle(allowedUnits: [.days, .hours, .minutes], width: spoken ? .wide : .condensedAbbreviated, maximumUnitCount: 2, fractionalPart: .hide(rounded: .down)).locale(locale)))
    }
    /// The same length of time, for a sentence that is about how much and not about when: 48 hours, 30 days.
    static func whole(hours: Int) -> String { Beside.length(Duration.seconds(hours * 3600).formatted(Duration.UnitsFormatStyle(allowedUnits: [hours >= 48 ? .days : .hours], width: .wide).locale(locale))) }
    static func whole(weeks: Int) -> String { Beside.length(Duration.seconds(weeks * 604_800).formatted(Duration.UnitsFormatStyle(allowedUnits: [.weeks], width: .wide).locale(locale))) }
    static func whole(minutes: Int) -> String { Beside.length(Duration.seconds(minutes * 60).formatted(Duration.UnitsFormatStyle(allowedUnits: [minutes % 60 == 0 ? .hours : .minutes], width: .wide).locale(locale))) }
    /// A pause of seconds as the choices in Settings write it: 2 s, 30 s. The system has only "2 secs" or "2s" for English.
    static func pause(_ s: TimeInterval) -> String {
        let n = Int(s.rounded()); if locale.language.languageCode?.identifier == "en" { return n.formatted(.number.locale(locale)) + "\u{a0}s" }
        return Duration.seconds(n).formatted(.units(allowed: [.seconds], width: .narrow).locale(locale))
    }
    static func ago(_ s: TimeInterval) -> String {
        guard s >= 90 else { return say("Figures.justNow") }
        let now = Date(); return Beside.length(Date.RelativeFormatStyle(allowedFields: s < 5400 ? [.minute] : s < 172800 ? [.hour] : [.day], presentation: .numeric, unitsStyle: .abbreviated, locale: locale, calendar: .current).format(now.addingTimeInterval(-s - 0.5)))
    }
}
