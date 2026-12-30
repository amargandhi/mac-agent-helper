import Foundation
import HelperCore

extension JobState.Open {
    /// Keep only what the shell can tell us about the result. A quoted example or the body of a here-document is data.
    static func command(_ command: String, id: String = "") -> Self? {
        let script = Array(String(decoding: command.utf8.prefix(8192), as: UTF8.self))
        var i = 0, steps = 0, tests = 0, lastTest = 0, commit = false, pipe = false, newline = false
        var family: JobCard.Family?, tool: String?, proof = Proof.both
        var words: [String] = [], word = "", quote: Character?, started = false
        var documents: [(String, Bool)] = [], delimiter: Bool?, redirect = false
        func finish() {
            guard started else { return }
            if let tabs = delimiter { documents.append((word, tabs)); delimiter = nil }
            else if !redirect { words.append(word) }
            redirect = false; word = ""; started = false
        }
        func step() {
            finish(); redirect = false
            guard !words.isEmpty else { return }
            defer { words.removeAll(keepingCapacity: true) }
            if newline { proof = .neither }
            steps += 1
            var args = words[...]
            while let first = args.first, let name = first.split(separator: "/").last {
                args = args.dropFirst()
                if assignment(first) { continue }
                if ["env", "time", "nice", "caffeinate", "sudo"].contains(String(name)) {
                    while let option = args.first, option.hasPrefix("-") {
                        args = args.dropFirst()
                        if ["-n", "-u", "-g", "-t", "-w", "-p", "-o"].contains(option), !(option == "-n" && name == "sudo"), !(option == "-p" && name == "time") { args = args.dropFirst() }
                    }
                    continue
                }
                if name == "git", words.joined(separator: " ").contains(#/(?:^|[\s/])git(?:\s+-[cC]\s*\S+|\s+-(?![cC])[\w-]+(?:=\S+)?)*\s+commit(?![\w-])/#) { commit = true }
                if let (kind, program) = runner(String(name), args) {
                    tests += 1; lastTest = steps
                    if tool == nil { tool = program; family = kind }
                    else if tool != program { family = .other }
                }
                if proof == .both, lastTest != steps, !preparation(words) { proof = .success }
                return
            }
        }
        func take(_ c: Character) -> Bool {
            guard i < script.count, script[i] == c else { return false }
            i += 1; return true
        }
        while i < script.count {
            let c = script[i]; i += 1
            if c == "\\", quote != "'", i < script.count {
                if !script[i].isNewline { started = true; word.append(script[i]) }
                i += 1; continue
            }
            if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
            if c == "'" || c == "\"" || c == "`" { quote = c; started = true }
            else if c == "#", !started { while i < script.count, !script[i].isNewline { i += 1 } }
            else if c.isNewline {
                step(); newline = steps > 0
                for (end, tabs) in documents {
                    while i < script.count {
                        if tabs { while take("\t") {} }
                        let from = i
                        while i < script.count, !script[i].isNewline { i += 1 }
                        let matches = script[from..<i].elementsEqual(end)
                        if i < script.count { i += 1 }
                        if matches { break }
                    }
                }
                documents.removeAll()
            } else if c == "<" || c == ">" || (c == "&" && take(">")) {
                if !word.isEmpty, word.allSatisfy(\.isNumber) { word = ""; started = false }
                finish(); redirect = true
                if c == "<", take("<") {
                    if !take("<") { delimiter = take("-") }
                } else if !take("&") { _ = take(">") }
            } else if ";|&".contains(c) {
                step()
                if c == "|" { pipe = true }
                if c != "&" || !take("&") { proof = .neither }
            } else if c.isWhitespace { finish() }
            else { word.append(c); started = true }
        }
        step()
        guard family != nil || commit else { return nil }
        if lastTest != steps || quote != nil || command.utf8.count >= 8192 { proof = .neither }
        if tests > 1, proof == .both { proof = .success }
        return Self(id: id, what: (tests > 0 ? 1 : 0) + (commit ? 2 : 0), family: (family ?? .other).rawValue,
                    proof: proof, commands: tests, piped: pipe)
    }

    private static func assignment(_ s: String) -> Bool {
        guard let end = s.firstIndex(of: "="), s.first?.isLetter == true || s.first == "_" else { return false }
        return s[..<end].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }
    private static func preparation(_ words: [String]) -> Bool {
        switch words[0] {
        case "cd", "pushd": return words.count == 2
        case "export": return words.count > 1 && words.dropFirst().allSatisfy(assignment)
        case "set": return true
        default: return words.allSatisfy(assignment)
        }
    }

    private static func runner(_ name: String, _ args: ArraySlice<String>) -> (JobCard.Family, String)? {
        guard !args.contains(where: { ["--help", "-h", "--version", "-V"].contains($0) }) else { return nil }
        func has(_ flags: String...) -> Bool { args.contains { flags.contains($0) } }
        switch name {
        case "swift":
            guard args.first == "test", args.dropFirst().first != "list", !has("--list-tests", "-l") else { return nil }
            return (.swiftTesting, name)
        case "xcodebuild":
            guard has("test"), !has("-dry-run", "-n", "-enumerate-tests") else { return nil }
            return (.swiftTesting, name)
        case "pytest", "py.test", "python", "python3":
            guard name == "pytest" || name == "py.test" || args.starts(with: ["-m", "pytest"]),
                  !has("--collect-only", "--co", "--fixtures", "--markers") else { return nil }
            return (.pytest, "pytest")
        case "cargo":
            guard let sub = args.first, !has("--no-run", "--list") else { return nil }
            if sub == "nextest", let action = args.dropFirst().first, action == "run" || action == "r" { return (.cargo, sub) }
            return sub == "test" ? (.cargo, name) : nil
        case "go":
            guard args.first == "test", !has("-c", "-list", "-n"), !args.contains(where: { $0.hasPrefix("-list=") }) else { return nil }
            return (.go, name)
        case "node": return has("--test") ? (.javascript, name) : nil
        case "vitest", "jest", "mocha", "npm", "pnpm", "yarn", "bun", "npx":
            var program = name, rest = args
            if !["vitest", "jest", "mocha"].contains(name) {
                rest = args.drop(while: { $0 == "run" || $0 == "exec" || $0.hasPrefix("-") })
                guard let sub = rest.first, ["test", "jest", "vitest", "mocha"].contains(sub) else { return nil }
                if sub != "test" { program = sub }
                rest = rest.dropFirst()
            }
            guard !has("--listTests", "--showConfig", "--init"), program != "vitest" || rest.first != "list" else { return nil }
            return (.javascript, program)
        case "echo", "printf", "grep", "rg", "cat", "sed", "awk", "ls", "cd", "pushd", "export", "set", "head", "tail", "less", "more", "find", "git": return nil
        case "sh", "bash", "zsh": return args.first?.contains("test") == true ? (.other, name) : nil
        default:
            return name == "rspec" || name.contains(#/(?:^|[-_.])tests?(?:$|[-_.])/#) || args.first == "test" ? (.other, name) : nil
        }
    }
}
