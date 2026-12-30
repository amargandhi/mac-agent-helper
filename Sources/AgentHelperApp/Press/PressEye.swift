import AppKit
import Vision

/// Finds text that ends in dots on the picture and not in what VoiceOver reads: it was cut off.
@MainActor enum PressEye {
    /// The app's own words that end in dots because more is asked after a press.
    private static let meant: [String] = (FileManager.default.enumerator(at: Bundle.main.bundleURL.appending(path: "AgentHelper_AppUI.bundle"), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "strings" }
        .flatMap { (NSDictionary(contentsOf: $0) as? [String: String])?.values.filter { $0.hasSuffix("…") }.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } } ?? [] }
    static func cut(_ w: NSWindow, _ nodes: [PressNode]) -> [(shown: String, whole: String?)] {
        guard let i = PressWatch.picture(UInt32(w.windowNumber), sharp: true) else { return [] }
        let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false
        if let l = ProcessInfo.processInfo.environment["AGENTHELPER_LANGUAGE"], !l.hasPrefix("en") { r.recognitionLanguages = [l.hasPrefix("zh") ? "zh-Hans" : l, "en-US"] }
        try? VNImageRequestHandler(cgImage: i).perform([r]); let said = nodes.flatMap { [$0.name, $0.value] }.filter { !$0.isEmpty }
        return (r.results ?? []).compactMap { o -> (shown: String, whole: String?)? in
            guard let t = o.topCandidates(1).first?.string, t.hasSuffix("…") || t.hasSuffix("...") || t.hasSuffix("..") else { return nil }
            let short = t.trimmingCharacters(in: .init(charactersIn: ".… ")); guard short.count > 1 else { return nil }
            func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }; let p = plain(short)
            if meant.contains(where: { p.count > 3 && $0.hasSuffix(p) || $0 == p }) { return nil }
            if said.contains(where: { ($0.hasSuffix("…") || $0.hasSuffix("...")) && (plain($0).hasSuffix(p) || p.hasSuffix(plain($0))) }) { return nil }      // written so
            return (t, said.filter { plain($0).contains(p) && plain($0).count > p.count }.min { $0.count < $1.count })
        }
    }
}
/// Joins the rows of all runs into press.json and press.md.
enum PressReport {
    static func write(_ f: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(at: f.appending(path: "rows"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
        let rows = try files.filter { $0.pathExtension == "json" }.flatMap { try JSONDecoder().decode([PressMode.Row].self, from: Data(contentsOf: $0)) }, stuck = files.filter { $0.pathExtension == "txt" }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; try e.encode(rows).write(to: f.appending(path: "press.json"))
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ") }
        func place(_ r: PressMode.Row) -> String { cell((r.path.map { $0.split(separator: "|").dropFirst().first.map(String.init) ?? $0 } + [r.name.isEmpty ? "(\(r.role))" : r.name]).joined(separator: " > ")) }
        let pressed = rows.filter { !["look", "off", "skipped"].contains($0.way) && $0.role != "text" }, bad = rows.filter { !$0.faults.isEmpty }, hangs = pressed.compactMap(\.hang).sorted(), firsts = pressed.compactMap(\.first).sorted()
        func at(_ a: [Double], _ p: Double) -> Int { a.isEmpty ? 0 : Int(a[min(a.count - 1, Int(Double(a.count) * p))]) }
        var out = "# Every control, pressed\n\n\(pressed.count) presses on \(Set(rows.map(\.scene)).count) screens, \(bad.count) with a fault. First change: half within \(at(firsts, 0.5)) ms, 95 of 100 within \(at(firsts, 0.95)) ms. Main thread held: half under \(at(hangs, 0.5)) ms, 95 of 100 under \(at(hangs, 0.95)) ms.\n"
        for s in stuck { out += "\nSTUCK for 45 seconds: \(s)\n" }
        // The same fault of the same kind of control on one page is one line.
        var short: [(key: String, page: String, fault: String, how: String, names: [String], screens: Set<String>)] = []
        for r in bad { for f in r.faults {
            let how = r.role + ", " + r.way, key = "\(r.page)|\(f)|\(how)"
            if let i = short.firstIndex(where: { $0.key == key }) { if !short[i].names.contains(place(r)) { short[i].names.append(place(r)) }; short[i].screens.insert(r.scene) } else { short.append((key, r.page, f, how, [place(r)], [r.scene])) }
        } }
        out += "\n## Faults in short\n\n| Page | Fault | Kind | Controls | Screens |\n|---|---|---|---|---|\n"
        for x in short.sorted(by: { ($0.page, $0.fault) < ($1.page, $1.fault) }) { out += "| \(x.page) | \(cell(x.fault)) | \(x.how) | \(x.names.prefix(4).map { String($0.prefix(90)) }.joined(separator: "; "))\(x.names.count > 4 ? " and \(x.names.count - 4) more" : "") | \(x.screens.count == 1 ? x.screens.first! : "\(x.screens.sorted()[0]) and \(x.screens.count - 1) more") |\n" }
        out += "\n## Faults, each\n\n| Screen | Control | How | Fault |\n|---|---|---|---|\n"; for r in bad { out += "| \(r.scene) | \(place(r)) | \(r.way) | \(cell(r.faults.joined(separator: "; ") + (r.note.map { " (\($0))" } ?? ""))) |\n" }
        for (page, all) in Dictionary(grouping: rows.filter { $0.way != "look" && $0.role != "text" }, by: \.page).sorted(by: { $0.key < $1.key }) {
            out += "\n## \(page)\n\n| Screen | Control | Kind | How | What happened | First ms | Held ms |\n|---|---|---|---|---|---|---|\n"
            for r in all { out += "| \(r.scene) | \(place(r)) | \(r.role) | \(r.way) | \(cell((r.did.prefix(5) + [r.note].compactMap(\.self)).joined(separator: "; ")).prefix(260)) | \(r.first.map { "\(Int($0))" } ?? "") | \(r.hang.map { "\(Int($0))" } ?? "") |\n" }
        }
        try Data(out.utf8).write(to: f.appending(path: "press.md")); print(out.prefix(400))
    }
}
