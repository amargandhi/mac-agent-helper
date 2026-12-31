import Foundation
import Testing
import HelperCore
@testable import AppUI

/// The texts of the app are in Sources/AppUI/Languages, one file for each language, and Neon writes them. `tools/language.py` puts them there.
struct LanguageTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let folder = root.appending(path: "Sources/AppUI/Languages")
    typealias Forms = [String: String]                                   // "" for a text without plurals
    static func texts(_ file: URL) throws -> [String: Forms] {
        let code = file.deletingPathExtension().lastPathComponent, all = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], strings = all?["strings"] as? [String: [String: Any]] ?? [:]
        return strings.mapValues { x in
            let l = (x["localizations"] as? [String: [String: Any]])?[code] ?? [:]
            func value(_ u: Any?) -> String { ((u as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String ?? "" }
            if l["stringUnit"] != nil { return ["": value(l)] }
            return ((l["variations"] as? [String: Any])?["plural"] as? [String: Any] ?? [:]).mapValues(value)
        }
    }
    static func files() throws -> [URL] { try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "xcstrings" } }
    static func swift() throws -> [(name: String, text: String)] {
        try ["Sources/AppUI", "Sources/AgentHelperApp"].flatMap { d in
            let e = FileManager.default.enumerator(at: root.appending(path: d), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
            return try e.filter { $0.pathExtension == "swift" }.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
        }
    }
    static func marks(_ s: String) -> Set<String> { Set(s.matches(of: #/%(\d+)\$(@|lld)/#).map { "\($0.1)\($0.2)" }) }

    /// Chinese has one kind of quotation mark here, and Japanese one counter for files and one for chats.
    @Test func quotationMarksAndCountersAreOfOneKind() throws {
        for (key, forms) in try Self.texts(Self.folder.appending(path: "zh-Hans.xcstrings")) { for t in forms.values { #expect(!t.contains { "「」『』".contains($0) }, "\(key): \(t)") } }
        for (key, forms) in try Self.texts(Self.folder.appending(path: "ja.xcstrings")) { for t in forms.values {
            #expect(t.firstMatch(of: #/%\d\$(lld|@) ?件の(保存済み)?ファイル|ファイル(が|を|は)?[^。、]{0,12}%\d\$(lld|@) ?件/#) == nil, "\(key): \(t)")
            #expect(t.firstMatch(of: #/%\d\$(lld|@) ?個のチャット(?!ファイル|フォルダ)/#) == nil, "\(key): \(t)")
        } }
    }
    @Test func everyTextTheCodeAsksForIsInTheList() throws {
        let known = try Self.texts(Self.folder.appending(path: "en-GB.xcstrings"))
        for (name, text) in try Self.swift() {
            for call in text.matches(of: #/say\(([^\n]*)/#) {
                for key in call.1.prefix(while: { $0 != "\n" }).matches(of: #/"([A-Z][A-Za-z]*(?:\.[A-Za-z0-9_-]+)+)"/#) { #expect(known[String(key.1)] != nil, "\(name) asks for \(key.1), which has no text. Neon writes it: see docs/LANGUAGES.md") }
            }
        }
    }
    /// A text typed straight into a view is seen by nobody who writes or translates. Only the made-up data of the previews may do so.
    @Test func noTextIsTypedIntoAView() throws {
        let typed = #/(?:\bText|\bButton|\bToggle|\bLabel|\bMenu|\bPicker|\bLink|\.help|\.accessibilityLabel|\.accessibilityHint|\.navigationTitle|\bTextField|\bSection)\("([^"\\]*[A-Za-z]{2}[^"\\]*)"/#
        for (name, text) in try Self.swift() where !name.contains("Preview") && !name.hasPrefix("RenderMode") {
            for m in text.replacing(#/(?m)^\s*\/\/.*$/#, with: "").matches(of: typed) where !Self.names.contains(String(m.1)) { Issue.record("\(name) shows “\(m.1)” without a key. Neon writes it: see docs/LANGUAGES.md") }
        }
    }
    /// A Mac with a name has one picture on every page: `MacIcon` finds it. A symbol made from its name drew the same Mac as two things.
    @Test func aNamedMacHasOnePicture() throws {
        for (name, text) in try Self.swift() where !["MacLines.swift", "MacPicture.swift", "Symbols.swift"].contains(name) {
            for wrong in ["LineSymbol(MacLook", "LineSymbol(Symbols.laptop", "LineSymbol(Symbols.macMini", "LineSymbol(Symbols.otherMac", "MacPicture(code:"] where text.contains(wrong) && Self.isSettings(name) { Issue.record("\(name) draws a Mac with \(wrong): use MacIcon") }
        }
    }
    static func isSettings(_ name: String) -> Bool { let r = root.appending(path: "Sources/AppUI/Settings"); return FileManager.default.enumerator(at: r, includingPropertiesForKeys: nil)!.contains { ($0 as? URL)?.lastPathComponent == name } }
    static let names: Set<String> = ["Claude", "Codex", "Antigravity", "Tailscale", "SSH", "VPN", "Mac mini"]

    /// The app may only offer a whole language, so one text less than the English is a failure here and leaves the language out of the app.
    @Test func everyLanguageHasEveryText() throws {
        let english = try Self.texts(Self.folder.appending(path: "en-GB.xcstrings"))
        #expect(english.count > 1000)
        for f in try Self.files() where f.lastPathComponent != "en-GB.xcstrings" {
            let mine = try Self.texts(f), code = f.deletingPathExtension().lastPathComponent
            #expect(Set(mine.keys) == Set(english.keys), "\(code): \(Set(english.keys).symmetricDifference(mine.keys).sorted().prefix(10))")
            for (key, forms) in mine {
                #expect(!forms.isEmpty && forms.values.allSatisfy { !$0.isEmpty }, "\(code) \(key)")
                guard let e = english[key]?[""] ?? english[key]?["other"], !Self.marks(e).isEmpty else { continue }
                for (form, text) in forms { #expect(Self.marks(text) == Self.marks(e) || form == "one" && Self.marks(text).union(["1lld"]) == Self.marks(e), "\(code) \(key): \(text)") }
            }
        }
    }

    /// One word for one thing. Where the reader's language has two, Neon chose one of them.
    /// `Find.words.` is never shown: it holds what somebody may type to find a page, other apps' words too.
    @Test(arguments: [("ja", "会話", "チャット"), ("zh-Hans", "应用程序", "App"), ("zh-Hans", "智能体", "Agent")]) func oneWordForOneThing(_ code: String, _ wrong: String, _ right: String) throws {
        for (key, forms) in try Self.texts(Self.folder.appending(path: code + ".xcstrings")) where !key.hasPrefix("Find.words.") { for t in forms.values where t.contains(wrong) { Issue.record("\(code) \(key) says \(wrong), the app says \(right): \(t)") } }
    }

    // MARK: Languages that no Swift file names
    private func words(_ code: String, _ key: String, _ values: any Sayable...) -> String? { Language(code, in: .module, locale: Locale(identifier: code)).text(key, values) }

    @Test func everyKindOfPluralIsUsed() {
        #expect([1, 2, 5, 22, 25].map { words("pl", "Count.chats", $0) } == ["one 1", "few 2", "many 5", "few 22", "many 25"])
        #expect([0, 1, 2, 5, 11, 100].map { words("ar", "Count.chats", $0)?.split(separator: " ").first.map(String.init) } == ["zero", "one", "two", "few", "many", "other"])
        #expect([0, 1, 5].map { words("lv", "Count.chats", $0)?.split(separator: " ").first.map(String.init) } == ["zero", "one", "other"])
    }
    @Test func aGapComesFromTheNearestLanguageAndThenFromEnglish() {
        #expect(words("zh-Hant-HK", "Dash.silent.one", "Mac") == "Mac 沒有回應")
        #expect(words("zh-Hant-HK", "Count.chats", 3) == "3 chats" && words("pl", "Panel.vpn") == say("Panel.vpn"))
        #expect(Language.nearest("zh-Hant-HK") == ["zh-Hant-HK", "zh-Hant", "zh", "en-GB"] && Language.nearest("en-GB") == ["en-GB"])
    }
    @Test func aNameKeepsItsPlaceInASentenceFromRightToLeft() {
        #expect(words("ar", "Dash.silent.one", "Mac mini (2)")?.contains("\u{2068}Mac mini (2)\u{2069}") == true)
        #expect(Language("ar", in: .module).isRightToLeft && !Language("pl", in: .module).isRightToLeft)
    }

    // MARK: Sentences of the helper
    @Test func theReaderMakesTheSentenceOfAnotherMac() throws {
        let sent = Room.Reason(what: "memory", text: "only 5% of memory left", said: Said("room.left", .percent(5)))
        let got = try JSONDecoder().decode(Room.Reason.self, from: JSONEncoder().encode(sent))
        #expect(got == sent && got.said?.words(in: Language("de", in: .module))?.hasPrefix("nur noch 5") == true)
        #expect(got.words == Language("en-GB").text("Helper.room.left", ["5%"]))
    }
    @Test func anOlderHelperKeepsItsEnglish() throws {
        let old = try JSONDecoder().decode(Room.Reason.self, from: Data(#"{"what":"memory","text":"only 5% of memory left"}"#.utf8))
        #expect(old.said == nil && old.words == "only 5% of memory left")
        // A newer one may send a code or a kind of value this app does not know.
        for said in [#"{"code":"room.moon","values":[{"count":3}]}"#, #"{"code":"room.left","values":[{"moon":3}]}"#, #"{"code":"../room"}"#] {
            let new = try JSONDecoder().decode(Room.Reason.self, from: Data(#"{"what":"memory","text":"something new","said":\#(said)}"#.utf8)); #expect(new.words == "something new")
        }
    }
    /// Neon writes every text. One it has not written yet is marked needs_review.
    @Test func everyTextIsNeons() throws {
        let file = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: Self.root.appending(path: "Sources/AppUI/Languages/en-GB.xcstrings")))
        guard case .object(let all)? = file["strings"] else { Issue.record("no texts"); return }
        for (k, v) in all where String(decoding: try JSONEncoder().encode(v), as: UTF8.self).contains("needs_review") { Issue.record("\(k) waits for Neon") }
    }
    /// The helper sends the name of a choice in English, with its id. A new choice needs its texts here too.
    @Test func everyChoiceOfTheHelperHasItsTexts() {
        let l = Language("en-GB")
        for s in SetupFields.all {
            #expect(l.text("Field.\(s.id)", []) != nil && l.text("Field.\(s.id).what", []) != nil, "\(s.id)")
            if let u = s.unit, u != "GB" { #expect(l.text("Field.unit.\(u)", []) != nil, "\(u)") }
            guard !["history.providers", "accounts.shown", "vpn.vendors", "vpn.apps", "vpn.through", "vpn.browsers_off", "vpn.sites", "menubar.sections"].contains(s.id) else { continue }     // names of products and websites, and sections named elsewhere
            for c in s.choices ?? [] { let v = c.value.string ?? ""; #expect(l.text("Field.\(s.id).\(v)", []) != nil || l.text("Field.kind.\(v)", []) != nil, "\(s.id) \(v)") }
        }
        #expect(l.text("Field.later", []) != nil)
        let mine = SetupField(SetupFields.byID["drives.watch"]!, value: nil, choices: [.init("d1", "Work SSD")], by: .default, byName: nil, at: nil, level: "manage", mayChange: true, missing: []).inWords(l)
        #expect(mine.choices?.first?.title == "Work SSD")     // a thing found on the Mac keeps its own name
    }
    /// Keeping, moving and clearing: every line the helper can send has its text, and nothing of the English is left in another language.
    @Test func whatIsSaidOfSavedChatsIsInEveryLanguage() throws {
        let en = Language("en-GB"), others = ["zh-Hans", "ja"].map { Language($0, in: .module, locale: Locale(identifier: $0)) }; #expect(KeptWords.all.count > 50)
        for x in KeptWords.all { for (s, n) in [(x.text, "3")] + (x.one.map { [($0, "1")] } ?? []) {
            let v = Dictionary(uniqueKeysWithValues: x.values.enumerated().map { ($1, $0 == 0 && x.one != nil ? n : "V\($0)") }), sent = v.reduce(s) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
            #expect(KeptSaid.t(x.key, v, in: en) == sent, "\(x.key)"); #expect(KeptSaid.words(sent, in: en) == sent)
            for l in others { let t = KeptSaid.words("  " + sent, in: l); #expect(t == "  " + (KeptSaid.t(x.key, v, in: l) ?? "none"), "\(l.code) \(x.key)"); #expect(t != "  " + sent, "\(l.code) \(x.key)") }
        } }
        let zh = others[0], ja = others[1], held = KeptWords.fill(KeptWords.clearedHeld, ["chats": "1", "place": "\"This Mac\"", "date": "26 Jan 2027"])
        #expect(KeptSaid.words(held, in: zh).contains("2027年1月26日") && !KeptSaid.words(held, in: zh).contains("This Mac")); #expect(KeptSaid.words(held + "\nSomething else", in: ja).hasSuffix("\nSomething else"))
        #expect(KeptSaid.words(KeptWords.fill(KeptWords.recordsBack, ["group": KeptWords.recordsTokens]), in: ja).contains("トークン")); #expect(KeptSaid.t("clearedHeld", ["place": "x"], in: zh) == nil && KeptSaid.t("nothing") == nil)
    }
    @Test func everyCodeOfTheHelperHasWords() throws {
        let judge = try String(contentsOf: Self.root.appending(path: "Sources/MacKit/RoomJudge.swift"), encoding: .utf8)
        let codes = judge.matches(of: #/"(room\.[A-Za-z.]*[A-Za-z])"/#).map { String($0.1) }; #expect(codes.count > 20)
        for c in codes { #expect(Language("en-GB").text("Helper.\(c)", []) != nil, "\(c)") }
    }
}

/// A wrong mark in a language file must not stop the app.
struct BadTextTests {
    /// Texts of plain words are put together without `String(format:)`. Every one comes out the same as the long way, also with too few values and with a number.
    @Test func theShortWaySaysTheSameAsTheLongOne() throws {
        for code in ["en-GB", "zh-Hans", "ja"] {
            let l = Language(code, in: .module, locale: Locale(identifier: code)), file = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: LanguageTests.root.appending(path: "Sources/AppUI/Languages/\(code).xcstrings")))
            guard case .object(let all)? = file["strings"] else { Issue.record("no texts"); continue }; #expect(all.count > 500)
            for (k, one) in all { for v in [[], ["Pro"], ["Pro", "50% %@", "Ü", "日本", "e", "f", "g", "h"], [3, "x", Int64(4), "y", 5, 6, 7, 8]] as [[any Sayable]] {
                if v.first is Int, String(decoding: try JSONEncoder().encode(one), as: UTF8.self).contains("\"variations\"") { continue }      // a plural goes the long way both times, and its forms take a word there, not a number: that would end the process
                #expect(l.text(k, v) == l.formatted(k, v), "\(code) \(k)"); #expect(l.text(k, v) == l.formatted(k, v), "\(code) \(k)") } }
        }
    }
    @Test func aValueOfAnotherKindIsStillShown() {
        let l = Language("en-GB")
        #expect(l.text("Dash.silent.one", [3]) == say("Dash.silent.one", "3"))
        #expect(l.text("Count.chats", ["three"]) == nil && l.text("Dash.silent.one", []) != nil)
        #expect(l.text("Panel.needsYou", ["Codex"]) == nil)          // a value too few
    }
}

/// Whole texts beside each other, and what macOS writes beside them.
struct BesideTests {
    private let en = Language("en-GB"), zh = Language("zh-Hans", in: .module, locale: Locale(identifier: "zh-Hans")), ja = Language("ja", in: .module, locale: Locale(identifier: "ja"))
    @Test func sentencesHaveARoomOnlyWhereTheScriptWantsOne() {
        #expect(Beside.sentences(["One.", nil, "", "Two."]) == "One. Two.")
        #expect(Beside.sentences(["第一句。", "第二句。"]) == "第一句。第二句。")
        #expect(SettingsWords.join("第一句。", "05:29") == "第一句。05:29" && SettingsWords.join("One.", "05:29") == "One. 05:29" && SettingsWords.join("a", "b") == "a · b")
    }
    @Test func aLabelHasTheColonOfItsLanguage() {
        #expect(Beside.label("Pro", "412", in: en) == "Pro: 412" && Beside.label("Pro", "412", in: zh) == "Pro：412" && Beside.label("Pro", "412", in: ja) == "Pro：412")
        #expect(Beside.after("Now:", "Off") == "Now: Off" && Beside.after("当前：", "关闭") == "当前：关闭")
    }
    @Test func lengthsAndNamesStandAsTheAppsOwnTextsDo() {
        #expect(Beside.length("1小时12分钟", in: zh) == "1 小时 12 分钟" && Beside.length("12 分前", in: ja) == "12分前" && Beside.length("1時間 51分", in: ja) == "1時間51分" && Beside.length("1 hr, 12 min", in: en) == "1 hr, 12 min")
        #expect(Beside.names("Codex和Claude Code", in: zh) == "Codex 和 Claude Code" && Beside.names("“Pro”和“mini”", in: zh) == "“Pro”和“mini”")
    }
}
