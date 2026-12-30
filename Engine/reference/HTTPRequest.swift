import Foundation

struct HTTPRequest {
    let destination: Destination
    private let method: String
    private let version: String
    private let authority: String
    private let path: String
    private let headers: [String]
    private(set) var code: String?       // what came with Proxy-Authorization: Basic
    private(set) var asksForThisPort = false
    var connect: Bool { method == "CONNECT" }

    init(_ header: String) throws {
        let lines = header.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ").map(String.init)
        guard parts.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(parts[2]),
              !header.replacingOccurrences(of: "\r\n", with: "").utf8.contains(where: { $0 < 32 && $0 != 9 }),
              !lines[0].contains("\t") else { throw ProxyError.malformed }
        method = parts[0]
        version = parts[2]
        var output = [String](), host: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), !line[..<colon].isEmpty,
                  !line[..<colon].contains(where: { $0.isWhitespace }) else { throw ProxyError.malformed }
            let key = line[..<colon].lowercased()
            if key == "host" {
                guard host == nil else { throw ProxyError.malformed }
                host = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            } else if key == "proxy-authorization" {
                let parts = line[line.index(after: colon)...].split(separator: " ")
                if parts.count == 2, parts[0].lowercased() == "basic" { code = Data(base64Encoded: String(parts[1])).flatMap { String(data: $0, encoding: .utf8) } }
            } else if !["connection","proxy-connection","keep-alive"].contains(key) {
                output.append(line)
            }
        }
        headers = output
        if method == "CONNECT" {
            authority = parts[1]
            destination = try Destination(authority: authority)
            path = ""
        } else if parts[1].lowercased().hasPrefix("http://") {
            let rest = parts[1].dropFirst(7)
            authority = String(rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
            destination = try Destination(authority: authority, defaultPort: 80)
            let suffix = rest.dropFirst(authority.count)
            path = (suffix.hasPrefix("/") ? "" : "/") + suffix
        } else if parts[1].hasPrefix("/"), let host {
            authority = host
            destination = try Destination(authority: host, defaultPort: 80)
            path = parts[1]
            asksForThisPort = true            // not a proxy request: a page or program looking at the port itself
        } else { throw ProxyError.malformed }
    }

    func forwarded(via proxy: Upstream?) -> String {
        let url = proxy == nil ? path : "http://" + authority + path
        var output = ["\(method) \(url) \(version)", "Host: \(authority)"] + headers
        if let auth = proxy?.authorization { output.append(auth) }
        // A subsequent request may need a different route.
        return output.joined(separator: "\r\n") + "\r\nConnection: close\r\n\r\n"
    }
}
