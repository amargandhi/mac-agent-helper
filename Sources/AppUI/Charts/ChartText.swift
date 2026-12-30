import AppKit
import SwiftUI
import HelperCore

/// Every word a chart shows or speaks. The texts are Neon's and stand with all others in Languages, under `Charts.` and the key.
/// `ChartKeys.swift` says which value comes where. A key without a text shows WAITING FOR NEON and never an invented text.
enum W {
    static let waiting = "WAITING FOR NEON"
    static func has(_ k: String) -> Bool { Language.current.text("Charts." + k, (chartValues[k] ?? []).map { _ in "" }) != nil }
    static func t(_ k: String, _ v: [String: String] = [:]) -> String { Language.current.text("Charts." + k, (chartValues[k] ?? []).map { v[$0] ?? "" }) ?? waiting }
    /// One and more are texts of their own.
    static func n(_ k: String, _ n: Int, _ v: [String: String] = [:]) -> String { t(n == 1 && has(k + ".one") ? k + ".one" : k + ".other", v.merging(["n": F.number(Double(n))]) { a, _ in a }) }
}
/// Numbers, times and lengths, all from the system for the language on screen. Nothing here is a word of ours.
enum F {
    static var locale: Locale { Figures.locale }
    static func percent(_ v: Double) -> String { let v = min(100, max(0, v)), r = v > 0 && v < 1 ? 1 : v > 99 && v < 100 ? 99 : v.rounded(); return (r / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale)) }
    static func number(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0)).locale(locale)) }
    static func clock(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
    static func day(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated).day()) }
    static func date(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: locale).day().month(.abbreviated)) }
    /// The time today, with its weekday up to a week away, with its date after that, and in another year with the year. The same rule as `Figures.when`.
    static func when(_ d: Date, _ now: Date) -> String {
        let c = Calendar.current; if c.isDate(d, inSameDayAs: now) { return clock(d) }
        let days = abs(c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: d)).day ?? 99), style = Date.FormatStyle(locale: locale)
        if days <= 7 { return d.formatted(style.weekday(.abbreviated)) + "\u{a0}" + clock(d) }
        return (c.isDate(d, equalTo: now, toGranularity: .year) ? date(d) : d.formatted(style.day().month(.abbreviated).year())) + " " + clock(d)
    }
    /// Two parts at most: "2 days, 19 hr", "1 hr, 39 min".
    static func span(_ s: TimeInterval, spoken: Bool = false) -> String {
        let s = max(60, s >= 36000 ? (s / 3600).rounded() * 3600 : (s / 60).rounded() * 60)
        return Beside.length(Duration.seconds(s).formatted(.units(allowed: [.days, .hours, .minutes], width: spoken ? .wide : .abbreviated, maximumUnitCount: 2).locale(locale)))
    }
    /// K and M on charts in every language, as developers write them (languages/PLAN.md).
    static func tokens(_ v: Double) -> String { v >= 1e9 ? "\((v / 1e9).formatted(.number.precision(.fractionLength(1)).locale(locale)))B" : v >= 1e7 ? "\(number(v / 1e6))M" : v >= 1e6 ? "\((v / 1e6).formatted(.number.precision(.fractionLength(1)).locale(locale)))M" : "\(number(v / 1e3))K" }
    static func bytes(_ gb: Double) -> String { Measurement(value: gb >= 1000 ? gb / 1000 : gb, unit: gb >= 1000 ? UnitInformationStorage.terabytes : .gigabytes).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(gb > 0 && (gb >= 1000 || gb < 10) ? 1 : 0))).locale(locale)) }
    /// How wide a text is on screen, with the digits as wide as charts draw them, so a place for it is right in every script.
    static func width(_ s: String, strong: Bool = false) -> CGFloat { (s as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: strong ? .semibold : .regular)]).width }
}
