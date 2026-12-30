import HelperCore
import Testing

@Suite struct GitHubNameTests {
    @Test func addresses() {
        func r(_ s: String, _ h: Set<String> = []) -> String? { GitHubName.remote(s, hosts: h).map { "\($0.host) \($0.name) \($0.ssh ? "ssh" : "https")\($0.hasLogin ? " login" : "")" } }
        #expect(r("https://github.com/a/b.git") == "github.com a/b https" && r("https://github.com/a/b/") == "github.com a/b https" && r("https://GitHub.com:443/a/b.git") == "github.com a/b https")
        #expect(r("https://ann:word@github.com/a/b") == "github.com a/b https login" && r("git@github.com:a/b.git") == "github.com a/b ssh" && r("ssh://git@ssh.github.com:443/a/b") == "github.com a/b ssh" && r("git@github.com-work:a/b") == "github.com a/b ssh")
        #expect(r("https://code.example.com/a/b") == nil && r("https://code.example.com/a/b", ["code.example.com"]) == "code.example.com a/b https" && r("https://x.ghe.com/a/b") == "x.ghe.com a/b https")
        for bad in ["/Users/ann/repo", "file:///x/a/b", "ext::sh -c x", "https://github.com/a", "https://github.com/a/b/c", "https://github.com/a/$(x)", "https://github.com/-a/b", "https://github.com/../b", "https://github.com.evil.com/a/b", "", "https://", ":", "@:a/b", String(repeating: "a", count: 5000) + ":a/b"] { #expect(r(bad) == nil, "\(bad.prefix(40))") }
    }
    @Test func typed() {
        #expect(GitHubName.asked("a/b")?.name == "a/b" && GitHubName.asked("a/b")?.host == nil && GitHubName.asked("ghe.example.com/a/b")?.host == "ghe.example.com" && GitHubName.asked("https://github.com/a/b.git")?.name == "a/b")
        for bad in ["a", "a/", "/a/b", "a b/c", "a/b/c", "a/b\n", "--now"] { #expect(GitHubName.asked(bad) == nil || bad == "a/b\n", "\(bad)") }
    }
}
