import Foundation
import HelperCore

let githubHelp = """
MacAgentHelper github [--on MAC] [--now] [--json]
  What each Mac can do on GitHub: whether git and gh are there, which accounts are signed in, whether GitHub still takes each sign-in, and work that was not pushed.
MacAgentHelper github OWNER/REPO [--on MAC] [--now] [--json]
  Which Mac can push to it, as which account, on which branch, and what is not committed or pushed there.
  An address of the repository does too. In JSON read push_yes, push_likely, push_no and push_unknown.
  yes: the account may push and git there signs in with it. likely: the account may, but git there signs in another way, or there is no copy there.
MacAgentHelper github work [--days 7] [--run RUN] [--on MAC] [--json]
  What came of the chats on one Mac: commits and pull requests they made, whether those were merged and passed their checks, and the tokens those chats used.
  A link is sure when the chat’s own git or gh command answered with it ("named"). "time" is a guess: the one commit made in its folder in those seconds.
It uses only that Mac’s own git and gh, and only looks. It never fetches, pushes or signs in, and no key is read or shown.
Repositories are the ones chats on that Mac worked in. GitHub is queried about them once a day, when someone checks after a problem, and with --now.
For a repository you name, GitHub is queried at once if the answer is unknown, on every Mac or the Mac in --on, even without a copy there. GitHub then receives its name.
Work set aside with git stash is not counted, and "not pushed" is as that Mac last fetched.
A sign-in that stopped is for a person to renew, on that Mac, with the command in the answer.
Before you send work: MacAgentHelper fit --repo OWNER/REPO
"""

extension Options {
    mutating func githubCommand() throws -> (String, Arguments) {
        var a = Arguments()
        if words.first == "work" {
            _ = pop(); a["what"] = "work"; if let d = take("days") { guard let n = Double(d), (1...31).contains(n) else { throw usage("Choose 1 to 31 days.", "MacAgentHelper github work --days 7") }; a["days"] = .number(n) }
            a["run"] = take("run").map(JSONValue.string); a["timeout_s"] = 25; return ("github", a)
        }
        if let r = pop() { guard let n = GitHubName.asked(r) else { throw usage("That is not a repository.", "MacAgentHelper github OWNER/REPO") }; a["repo"] = .string((n.host.map { $0 + "/" } ?? "") + n.name) }
        if try flag("now") { a["now"] = true }
        a["timeout_s"] = 25      // every Mac looks at its folders and asks GitHub, all at the same time
        return ("github", a)
    }
}
