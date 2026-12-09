import Foundation
import XCTest
@testable import HubKit

final class WorkflowFileTests: XCTestCase {
    func testNoDispatch() {
        XCTAssertNil(WorkflowFile.dispatchInputs(in: "on:\n  push:\n    branches: [main]\njobs: {}\n"))
    }

    func testInlineDispatch() {
        XCTAssertEqual(WorkflowFile.dispatchInputs(in: "on: [push, workflow_dispatch]\n"), [])
        XCTAssertEqual(WorkflowFile.dispatchInputs(in: "on: workflow_dispatch\n"), [])
        XCTAssertEqual(WorkflowFile.dispatchInputs(in: "on:\n  - push\n  - workflow_dispatch\n"), [])
    }

    func testDispatchWithoutInputs() {
        XCTAssertEqual(WorkflowFile.dispatchInputs(in: "on:\n  workflow_dispatch:\n  push:\njobs:\n"), [])
    }

    func testInputs() throws {
        let yaml = """
        name: Deploy
        on:
          push:
            branches: [main]
          workflow_dispatch:
            inputs:
              environment:
                description: 'Where to deploy' # comment
                required: true
                default: staging
                type: choice
                options:
                  - staging
                  - "production"
              dry_run:
                type: boolean
                default: false
              tags:
                options: [a, 'b']
          schedule:
            - cron: '0 0 * * *'
        jobs:
          deploy:
            runs-on: ubuntu-latest
        """
        let inputs = try XCTUnwrap(WorkflowFile.dispatchInputs(in: yaml))
        XCTAssertEqual(inputs.map(\.name), ["environment", "dry_run", "tags"])
        XCTAssertEqual(inputs[0].description, "Where to deploy")
        XCTAssertTrue(inputs[0].required)
        XCTAssertEqual(inputs[0].defaultValue, "staging")
        XCTAssertEqual(inputs[0].kind, .choice)
        XCTAssertEqual(inputs[0].options, ["staging", "production"])
        XCTAssertEqual(inputs[1].kind, .boolean)
        XCTAssertEqual(inputs[1].defaultValue, "false")
        XCTAssertEqual(inputs[2].options, ["a", "b"])
    }
}

final class GHCLITests: XCTestCase {
    func testParsesAccounts() throws {
        let json = """
        {"hosts":{"github.com":[
          {"state":"success","active":true,"host":"github.com","login":"alice"},
          {"state":"error","active":false,"host":"github.com","login":"broken"},
          {"state":"success","active":false,"host":"github.com","login":"bob"}]}}
        """
        let accounts = try GHCLI.parseAccounts(Data(json.utf8))
        XCTAssertEqual(accounts.map(\.login), ["alice", "bob"])
    }
}

final class RunPhaseTests: XCTestCase {
    func run(_ status: String, _ conclusion: String?) -> WorkflowRun {
        WorkflowRun(
            id: 1, repo: "o/r", name: "ci", title: "t", status: status, conclusion: conclusion, branch: "main",
            event: "push", url: URL(string: "https://github.com")!, createdAt: .now, updatedAt: .now,
            runNumber: 1, runAttempt: 1, actor: nil, actorAvatar: nil, accountID: "a")
    }

    func testPhases() {
        XCTAssertEqual(run("in_progress", nil).phase, .running)
        XCTAssertEqual(run("waiting", nil).phase, .waiting)
        XCTAssertEqual(run("completed", "timed_out").phase, .failure)
        XCTAssertEqual(run("completed", "success").phase, .success)
        XCTAssertTrue(run("queued", nil).isActive)
    }
}

final class LocalTests: XCTestCase {
    func testRemoteURLs() {
        XCTAssertEqual(Git.repo(fromRemote: "git@github.com:menico/cpx.git")?.nameWithOwner, "menico/cpx")
        XCTAssertEqual(Git.repo(fromRemote: "https://github.com/menico/cpx")?.nameWithOwner, "menico/cpx")
        XCTAssertEqual(Git.repo(fromRemote: "https://user@github.com/menico/cpx.git")?.nameWithOwner, "menico/cpx")
        XCTAssertEqual(Git.repo(fromRemote: "ssh://git@github.example.com:22/team/app.git")?.host, "github.example.com")
        XCTAssertNil(Git.repo(fromRemote: "/local/path/repo"))
    }

    func testOriginInConfig() {
        let config = """
        [core]
        \tbare = false
        [remote "upstream"]
        \turl = git@github.com:other/repo.git
        [remote "origin"]
        \turl = git@github.com:me/repo.git
        \tfetch = +refs/heads/*:refs/remotes/origin/*
        """
        XCTAssertEqual(Git.originURL(inConfig: config), "git@github.com:me/repo.git")
    }

    func testOriginOfWorktree() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hub-\(UUID().uuidString)")
        let main = root.appendingPathComponent("repo")
        let gitDir = main.appendingPathComponent(".git")
        try fm.createDirectory(at: gitDir.appendingPathComponent("worktrees/pr-1"), withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = https://github.com/acme/widget.git\n".write(to: gitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: gitDir.appendingPathComponent("worktrees/pr-1/commondir"), atomically: true, encoding: .utf8)
        let worktree = root.appendingPathComponent("repo-worktrees/pr-1/src")
        try fm.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "gitdir: \(gitDir.path)/worktrees/pr-1\n".write(to: root.appendingPathComponent("repo-worktrees/pr-1/.git"), atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: root) }

        XCTAssertEqual(Git.origin(of: worktree.path)?.nameWithOwner, "acme/widget")
        XCTAssertEqual(Git.origin(of: main.path)?.nameWithOwner, "acme/widget")
        let resolve = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        XCTAssertEqual(Git.findClones(in: [root.path])["acme/widget"]?.map(resolve), [resolve(main.path)])
    }

    func testCpxConfig() {
        let config = CpxConfig.parse(config: """
        version = 1
        [profiles.work]
        dir = "/Users/me/.claude-work"
        color = "#5dc794"
        [profiles.work.resources]
        settings = "own"
        [profiles.side]
        dir = "/Users/me/.claude-side"
        """, bindings: """
        [[bindings]]
        path = "/Users/me/Work"
        profile = "side"
        provider = "claude"
        [[bindings]]
        path = "/Users/me/Work/side"
        profile = "work"
        provider = "claude"
        [[bindings]]
        path = "/Users/me/Work/x"
        profile = "gpt"
        provider = "codex"
        """)
        XCTAssertEqual(config.profiles.map(\.name), ["work", "side"])
        XCTAssertEqual(config.profiles.first?.color, "#5dc794")
        XCTAssertEqual(config.boundProfile(for: "/Users/me/Work/side/app"), "work")
        XCTAssertEqual(config.boundProfile(for: "/Users/me/Work/app"), "side")
        XCTAssertNil(config.boundProfile(for: "/Users/me/Workshop"))
        XCTAssertEqual(config.bindings.count, 2)
    }

    func testSessionParse() throws {
        let lines = [
            #"{"type":"user","isMeta":true,"message":{"content":"<command-name>/login</command-name>"},"sessionId":"s1","cwd":"/r","gitBranch":"main","timestamp":"2026-10-30T10:00:00.000Z"}"#,
            #"{"type":"user","message":{"content":[{"type":"text","text":"Fix the flaky test\nin CI"}]},"sessionId":"s1","cwd":"/r","gitBranch":"fix/flaky"}"#,
            #"{"type":"assistant","message":{"content":[]},"sessionId":"s1","cwd":"/r","gitBranch":"HEAD"}"#,
        ]
        let session = try XCTUnwrap(SessionIndex.parse(
            head: Data(lines.joined(separator: "\n").utf8), tail: Data(), path: "/p.jsonl", configDir: "/c", modified: .now))
        XCTAssertEqual(session.id, "s1")
        XCTAssertEqual(session.branches, ["main", "fix/flaky"])
        XCTAssertEqual(session.prompt, "Fix the flaky test in CI")
    }
}

final class ReviewTests: XCTestCase {
    func testLinks() {
        XCTAssertEqual(GitHubLink.parse("https://github.com/menico/cpx/pull/12/files"), .pullRequest(repo: "menico/cpx", number: 12))
        XCTAssertEqual(GitHubLink.parse(" https://github.com/menico/cpx/issues/7 "), .issue(repo: "menico/cpx", number: 7))
        XCTAssertEqual(GitHubLink.parse("https://github.com/a/b/actions/runs/99/job/1"), .run(repo: "a/b", id: 99))
        XCTAssertEqual(GitHubLink.parse("https://github.com/a/b"), .repository("a/b"))
        XCTAssertNil(GitHubLink.parse("fix login"))
    }

    func testWorktreeList() {
        let text = """
        worktree /r/app
        HEAD aaa
        branch refs/heads/main

        worktree /r/app-worktrees/pr-12
        HEAD bbb
        branch refs/heads/feat/x

        worktree /r/app-worktrees/run-5
        HEAD ccc
        detached

        """
        let trees = Git.parseWorktrees(text, clone: "/r/app")
        XCTAssertEqual(trees.map(\.path), ["/r/app", "/r/app-worktrees/pr-12", "/r/app-worktrees/run-5"])
        XCTAssertEqual(trees[1].branch, "feat/x")
        XCTAssertEqual(trees[1].pullRequestNumber, 12)
        XCTAssertNil(trees[2].branch)
        XCTAssertFalse(trees[1].madeByClaude)
        XCTAssertTrue(Worktree(path: "/r/app/.claude/worktrees/cool-name", clone: "/r/app").madeByClaude)
    }

    func testGhosttyLook() {
        var look = TerminalLook()
        look.apply("""
        font-family = "JetBrainsMono Nerd Font"
        font-size = 14
        theme = light:Day,dark:Night
        background = 101010
        """, darkMode: true) { name in
            name == "Night" ? "background = #000000\nforeground = #eeeeee\npalette = 1=#ff0000" : nil
        }
        XCTAssertEqual(look.fontFamily, "JetBrainsMono Nerd Font")
        XCTAssertEqual(look.fontSize, 14)
        XCTAssertEqual(look.background, "#101010") // the file's own colour beats the theme
        XCTAssertEqual(look.foreground, "#eeeeee")
        XCTAssertEqual(look.palette[1], "#ff0000")
    }

    func file(_ name: String, _ patch: String) -> PRFile {
        PRFile(filename: name, status: "modified", additions: 1, deletions: 1, patch: patch)
    }

    func testClaudeReviewParseAndAnchor() throws {
        let patch = "@@ -10,3 +10,3 @@\n keep\n-old\n+new\n keep2"
        let numbered = ClaudeReview.numberedDiff([file("a.swift", patch)])
        XCTAssertTrue(numbered.contains("R10  keep"))
        XCTAssertTrue(numbered.contains("L11 -old"))
        XCTAssertTrue(numbered.contains("R11 +new"))
        XCTAssertTrue(numbered.contains("R12  keep2"))

        let inner = #"{"summary":"Swaps old for new.","verdict":"comment","risks":[{"level":"low","text":"t"}],"comments":[{"path":"a.swift","line":11,"side":"RIGHT","body":"why?"},{"path":"a.swift","line":40,"side":"RIGHT","body":"off the diff"},{"path":"a.swift","line":11,"side":"LEFT","body":"old"}]}"#
        let envelope = try String(data: JSONSerialization.data(withJSONObject: ["type": "result", "result": "Here:\n```json\n\(inner)\n```", "total_cost_usd": 0.12, "session_id": "abc"]), encoding: .utf8)!
        let review = try XCTUnwrap(ClaudeReview.parse("noise from a shell\n" + envelope))
        XCTAssertEqual(review.summary, "Swaps old for new.")
        XCTAssertEqual(review.costUSD, 0.12)
        XCTAssertEqual(review.sessionID, "abc")
        let anchored = review.anchored(to: [file("a.swift", patch)])
        XCTAssertEqual(anchored.comments.map(\.body), ["why?", "old"])
        XCTAssertEqual(anchored.risks.last?.text, "off the diff") // kept, as a risk
        XCTAssertTrue(ClaudeReview.codeReviewPrompt(for: PullRequest.sample).hasPrefix("/code-review:code-review https://github.com/o/r/pull/7"))
    }
}

final class StructuredOutputTests: XCTestCase {
    func testReadsStructuredOutputOverProse() throws {
        let envelope = #"{"type":"result","result":"Looks fine overall, one nit.","session_id":"s1","total_cost_usd":0.1,"#
            + #""structured_output":{"summary":"Adds a step.","verdict":"comment","risks":[],"#
            + #""comments":[{"path":"a.yml","line":4,"side":"RIGHT","body":"Quote this."}]}}"#
        let review = try XCTUnwrap(ClaudeReview.parse("noise from a hook\n" + envelope))
        XCTAssertEqual(review.summary, "Adds a step.")
        XCTAssertEqual(review.comments.first?.path, "a.yml")
        XCTAssertEqual(review.sessionID, "s1")
    }
}

final class SuggestionIDTests: XCTestCase {
    func testIDIsStableAcrossLaunches() {
        let s = ClaudeReview.Suggestion(path: "a.swift", line: 3, side: .right, body: "Use a guard here.")
        // FNV-1a of the body, fixed: hashValue would change every launch.
        XCTAssertEqual(s.id, "a.swift:RIGHT:3:ebf5f51811474b16")
        XCTAssertEqual(s.id, ClaudeReview.Suggestion(path: "a.swift", line: 3, side: .right, body: "Use a guard here.").id)
        XCTAssertNotEqual(s.id, ClaudeReview.Suggestion(path: "a.swift", line: 3, side: .right, body: "Use a guard there.").id)
    }
}

extension PullRequest {
    static let sample = PullRequest(
        nodeID: "n", number: 7, title: "t", body: "", url: URL(string: "https://github.com/o/r/pull/7")!, repo: "o/r",
        author: "a", authorAvatar: nil, isDraft: false, createdAt: .now, updatedAt: .now, additions: 1, deletions: 0,
        changedFiles: 1, reviewDecision: nil, mergeable: .mergeable, checks: nil, headRef: "h", baseRef: "main",
        lane: .reviewRequested, accountID: "a", linkedIssues: [])
}

final class CpxUsageTests: XCTestCase {
    // What `cpx --json usage` printed on this Mac, trimmed.
    let cli = """
    {"accounts":[
     {"profile":"work","provider":"claude","directory":"/h/.claude-work","command":"claude-work",
      "usage":{"provider":"claude","windows":[{"id":"session","title":"5-hour","usedPercent":85.0,"resetsAtEpoch":1793000000},
                {"id":"weekly","title":"Weekly","usedPercent":3.0}],"source":"oauth","fetchedAt":1792990000}},
     {"profile":"side","provider":"claude","directory":"/h/.claude-side","command":"claude-side",
      "usage":{"provider":"claude","windows":[{"id":"session","title":"5-hour","usedPercent":0.0},{"id":"weekly","title":"Weekly","usedPercent":5.0}],"source":"oauth","fetchedAt":1792990000}},
     {"profile":"spare","provider":"claude","directory":"/h/.claude-spare","command":"claude-spare","error":{"kind":"tokenExpired","command":"claude-spare"}},
     {"profile":null,"provider":"claude","directory":"/h/.claude","command":"claude",
      "usage":{"provider":"claude","windows":[{"id":"session","title":"5-hour","usedPercent":2.0},{"id":"weekly","title":"Weekly","usedPercent":44.0}],"source":"oauth","fetchedAt":1792990000}},
     {"profile":null,"provider":"codex","directory":"/h/.codex","command":"codex","error":{"kind":"cli","detail":"codex app-server exited before answering"}}
    ]}
    """

    func testReadsClaudeAccountsOnly() throws {
        let usage = try XCTUnwrap(CpxUsage.parse(Data(cli.utf8)))
        XCTAssertEqual(usage.accounts.count, 4)
        XCTAssertEqual(usage.account("work")?.session?.usedPercent, 85)
        XCTAssertEqual(usage.account(nil)?.weekly?.usedPercent, 44)
        XCTAssertTrue(usage.account("spare")?.isLoginProblem == true)
        XCTAssertEqual(usage.account("work")?.tightest?.id, "session")
        XCTAssertNil(usage.writtenAt)
    }

    func testReadsTheAppSnapshot() throws {
        let snapshot = "{\"writtenAt\":\"2026-11-02T06:30:00Z\"," + cli.dropFirst()
        let usage = try XCTUnwrap(CpxUsage.parse(Data(snapshot.utf8)))
        XCTAssertNotNil(usage.writtenAt)
        XCTAssertEqual(usage.accounts.count, 4)
    }

    func testSuggestsTheRoomiestSignedInProfile() throws {
        let usage = try XCTUnwrap(CpxUsage.parse(Data(cli.utf8)))
        XCTAssertTrue(CpxUsage.isNearLimit(usage.account("work")!))
        XCTAssertFalse(CpxUsage.isNearLimit(usage.account("side")!))
        XCTAssertEqual(usage.roomiest(among: ["work", "side", "spare", nil], excluding: "work")?.profile, "side")
    }
}

final class ReviewPersonaTests: XCTestCase {
    func testPromptUsesThePersonasLens() {
        let architect = ClaudeReview.prompt(for: .sample, files: [], hasCheckout: true, focus: nil, persona: .architect)
        XCTAssertTrue(architect.contains("Review as a software architect"))
        XCTAssertFalse(architect.contains("Review the diff for correctness bugs"))
        let general = ClaudeReview.prompt(for: .sample, files: [], hasCheckout: true, focus: nil)
        XCTAssertTrue(general.contains("Review the diff for correctness bugs"))
    }

    func testCodeReviewPromptAddsTheLensOnlyForAPersona() {
        XCTAssertFalse(ClaudeReview.codeReviewPrompt(for: .sample).contains("particular perspective"))
        let security = ClaudeReview.codeReviewPrompt(for: .sample, persona: .security)
        XCTAssertTrue(security.hasPrefix("/code-review:code-review "))
        XCTAssertTrue(security.contains("application security engineer"))
    }

    func testCustomPersonasSaveAndAMissingOneFallsBackToGeneral() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "persona-test-\(UUID().uuidString)"))
        let mine = ReviewPersona(name: "Platform", lens: "Check the platform contracts.")
        ReviewPersona.saveCustom([mine], defaults)
        XCTAssertEqual(ReviewPersona.all(defaults).last, mine)
        XCTAssertEqual(ReviewPersona.named(mine.id, defaults), mine)
        XCTAssertEqual(ReviewPersona.named("gone", defaults), .general)
        XCTAssertFalse(mine.isBuiltIn)
        XCTAssertTrue(ReviewPersona.architect.isBuiltIn)
    }
}

final class ThreadTests: XCTestCase {
    private func comment(_ author: String) -> ReviewComment {
        ReviewComment(id: UUID().uuidString, databaseID: 1, author: author, authorAvatar: nil, body: "x", createdAt: .now, url: nil)
    }
    private func thread(_ authors: [String], resolved: Bool = false) -> ReviewThread {
        ReviewThread(id: "t", path: "a.swift", line: 3, originalLine: 3, side: .right, isResolved: resolved, isOutdated: false,
                     comments: authors.map(comment))
    }

    func testItIsYourTurnWhenSomeoneElseAnsweredLast() {
        XCTAssertTrue(thread(["me", "author"]).waitsOn("Me"))
        XCTAssertFalse(thread(["me", "author", "me"]).waitsOn("me"))
        XCTAssertFalse(thread(["me"]).waitsOn("me"))
        XCTAssertFalse(thread(["other", "author"]).waitsOn("me"), "not your thread")
        XCTAssertFalse(thread(["me", "author"], resolved: true).waitsOn("me"))
    }

    func testThreadCheckReadsStructuredOutput() throws {
        let envelope = #"{"type":"result","result":"It is fixed.","structured_output":{"addressed":"partly","assessment":"Null case still open.","reply":"Thanks! One more: the nil case.","resolve":false}}"#
        let check = try XCTUnwrap(ThreadCheck.parse("noise\n" + envelope))
        XCTAssertEqual(check.addressed, "partly")
        XCTAssertFalse(check.resolve)
        XCTAssertNil(ThreadCheck.parse(#"{"type":"result","result":"no schema"}"#))
    }
}

final class ReviewInboxTests: XCTestCase {
    func testParse() throws {
        let item = try XCTUnwrap(ReviewInbox.parse("pr: PR_1\npath: ./src/a.ts\nline: 42\nside: LEFT\n---\nUse a map here.\n\n---\nSecond paragraph.\n"))
        XCTAssertEqual(item.pullRequestID, "PR_1")
        XCTAssertEqual(item.comment.path, "src/a.ts")
        XCTAssertEqual(item.comment.line, 42)
        XCTAssertEqual(item.comment.side, .left)
        XCTAssertEqual(item.comment.body, "Use a map here.\n\n---\nSecond paragraph.")
        XCTAssertTrue(item.comment.fromClaude)
    }

    func testRejectsBadInput() {
        XCTAssertNil(ReviewInbox.parse("pr: PR_1\npath: a.ts\nline: x\n---\nbody"))
        XCTAssertNil(ReviewInbox.parse("pr: PR_1\npath: /etc/a\nline: 1\n---\nbody"))
        XCTAssertNil(ReviewInbox.parse("pr: PR_1\npath: a.ts\nline: 1\n---\n  \n"))
        XCTAssertNil(ReviewInbox.parse("path: a.ts\nline: 1\n---\nbody"))
    }

    func testHelperWritesWhatParseReads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)'s")
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("gh-hub-comment-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: script) }
        try ReviewInbox.helperScript(inbox: dir.path).write(to: script, atomically: true, encoding: .utf8)

        func run(_ args: [String], stdin: String, pr: String? = "PR_9") throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [script.path] + args
            var env = ProcessInfo.processInfo.environment
            env["GH_HUB_PR"] = pr
            p.environment = env
            let pipe = Pipe()
            p.standardInput = pipe
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            pipe.fileHandleForWriting.write(Data(stdin.utf8))
            try pipe.fileHandleForWriting.close()
            p.waitUntilExit()
            return p.terminationStatus
        }

        XCTAssertEqual(try run(["src/it's.ts", "7", "--old"], stdin: "Don't drop this check.\n`$HOME` stays literal.\n"), 0)
        XCTAssertNotEqual(try run(["a.ts", "seven"], stdin: "x"), 0)
        XCTAssertNotEqual(try run(["a.ts", "1"], stdin: "  \n"), 0)
        XCTAssertNotEqual(try run(["a.ts", "1"], stdin: "x", pr: nil), 0)

        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == ReviewInbox.fileExtension }
        XCTAssertEqual(files.count, 1)
        let item = try XCTUnwrap(ReviewInbox.parse(String(contentsOf: files[0], encoding: .utf8)))
        XCTAssertEqual(item.pullRequestID, "PR_9")
        XCTAssertEqual(item.comment.path, "src/it's.ts")
        XCTAssertEqual(item.comment.line, 7)
        XCTAssertEqual(item.comment.side, .left)
        XCTAssertEqual(item.comment.body, "Don't drop this check.\n`$HOME` stays literal.")
    }

    func testClaudeFailureReadsTheErrorEnvelope() throws {
        let output = #"{"type":"result","subtype":"success","is_error":true,"result":"Failed to authenticate: OAuth session expired and could not be refreshed","num_turns":1}"#
        XCTAssertNil(ClaudeReview.parse(output))
        let failure = try XCTUnwrap(ClaudeReview.failure(in: output))
        XCTAssertEqual(failure.message, "Failed to authenticate: OAuth session expired and could not be refreshed")
        XCTAssertTrue(failure.needsLogin)
        XCTAssertEqual(ClaudeReview.failure(in: #"{"type":"result","subtype":"error_max_turns","is_error":true}"#)?.needsLogin, false)
        XCTAssertNil(ClaudeReview.failure(in: #"{"type":"result","is_error":false,"result":"ok"}"#))
        XCTAssertNil(ClaudeReview.failure(in: "not json"))
    }
}

final class SinceReviewTests: XCTestCase {
    func testGitHubLinks() {
        let pr = PullRequest.sample
        XCTAssertEqual(pr.repoURL.absoluteString, "https://github.com/o/r")
        XCTAssertEqual(pr.authorURL.absoluteString, "https://github.com/a")
        XCTAssertEqual(pr.branchURL("feat/x").absoluteString, "https://github.com/o/r/tree/feat/x")
        XCTAssertEqual(pr.filesURL.absoluteString, "https://github.com/o/r/pull/7/files")
    }

    func testNewCommitsNeedsBothCommits() {
        var pr = PullRequest.sample
        XCTAssertFalse(pr.hasCommitsSinceMyReview)
        pr.myReviewCommit = "aaa"; pr.headCommit = "aaa"
        XCTAssertFalse(pr.hasCommitsSinceMyReview)
        pr.headCommit = "bbb"
        XCTAssertTrue(pr.hasCommitsSinceMyReview)
    }

    func testRepliesAfterMyReview() {
        let reviewed = Date(timeIntervalSince1970: 1000)
        func c(_ id: String, _ who: String, _ t: TimeInterval, _ body: String = "x") -> ReviewComment {
            ReviewComment(id: id, databaseID: nil, author: who, authorAvatar: nil, body: body,
                          createdAt: Date(timeIntervalSince1970: t), url: nil)
        }
        let mine = ReviewThread(id: "t1", path: "a.swift", line: 3, originalLine: 3, side: .right, isResolved: false, isOutdated: false,
                                comments: [c("1", "Me", 900), c("2", "bob", 1100, "fixed")])
        let other = ReviewThread(id: "t2", path: "b.swift", line: 9, originalLine: 9, side: .right, isResolved: false, isOutdated: false,
                                 comments: [c("3", "carol", 500), c("4", "bob", 1200, "ok")])
        var review = TimelineEntry(id: "r", kind: .review("COMMENTED"), author: "bob", authorAvatar: nil, body: "",
                                   date: Date(timeIntervalSince1970: 1100))
        review.lineComments = [.init(path: "a.swift", line: 3, body: "fixed")]
        let timeline = [
            TimelineEntry(id: "old", kind: .comment, author: "bob", authorAvatar: nil, body: "before", date: Date(timeIntervalSince1970: 800)),
            TimelineEntry(id: "self", kind: .comment, author: "me", authorAvatar: nil, body: "mine", date: Date(timeIntervalSince1970: 1300)),
            TimelineEntry(id: "new", kind: .comment, author: "bob", authorAvatar: nil, body: "pushed a fix", date: Date(timeIntervalSince1970: 1400)),
            review,
        ]
        let conv = PRConversation(headSHA: "h", mergeState: "CLEAN", canEnableAutoMerge: false, canDisableAutoMerge: false,
                                  canUpdateBranch: false, autoMergeMethod: nil, requestedReviewers: [], suggestedReviewers: [],
                                  threads: [mine, other], timeline: timeline)
        let replies = conv.replies(since: reviewed, me: "me")
        XCTAssertEqual(replies.map(\.id), ["2", "4", "new"])
        XCTAssertEqual(replies.first?.inYourThread, true)
        XCTAssertEqual(replies[1].inYourThread, false)
        XCTAssertEqual(replies.first?.path, "a.swift")
    }
}

final class ReReviewTests: XCTestCase {
    func testFocusListsCommitsAndYourOpenThreads() {
        func c(_ who: String, _ body: String) -> ReviewComment {
            ReviewComment(id: UUID().uuidString, databaseID: nil, author: who, authorAvatar: nil, body: body, createdAt: .now, url: nil)
        }
        let yours = ReviewThread(id: "1", path: "a.swift", line: 4, originalLine: 4, side: .right, isResolved: false, isOutdated: false,
                                 comments: [c("Me", "Guard against nil here"), c("bob", "done")])
        let resolved = ReviewThread(id: "2", path: "b.swift", line: 1, originalLine: 1, side: .right, isResolved: true, isOutdated: false,
                                    comments: [c("me", "rename this")])
        let others = ReviewThread(id: "3", path: "c.swift", line: 2, originalLine: 2, side: .right, isResolved: false, isOutdated: false,
                                  comments: [c("carol", "typo")])
        let code = CodeSinceReview(commits: [NewCommit(sha: "abcdef123", message: "Fix nil\n\nbody", author: "bob", date: nil, url: nil)],
                                   files: ["a.swift"], rewritten: false)
        let focus = ClaudeReview.reReviewFocus(code: code, threads: [yours, resolved, others], me: "me")
        XCTAssertTrue(focus.contains("abcdef1 Fix nil (bob)"))
        XCTAssertTrue(focus.contains("touched since: a.swift"))
        XCTAssertTrue(focus.contains("a.swift:4"))
        XCTAssertTrue(focus.contains("Guard against nil here"))
        XCTAssertFalse(focus.contains("rename this"))
        XCTAssertFalse(focus.contains("typo"))
        XCTAssertFalse(focus.contains("force-pushed"))
    }
}

final class PriorFindingsTests: XCTestCase {
    func testReReviewListsEarlierFindingsAndWhatWasHandled() {
        var earlier = ClaudeReview(summary: "s", verdict: "comment",
                                   risks: [.init(level: "high", text: "Token leaks\ninto logs", path: "a.swift")],
                                   comments: [.init(path: "a.swift", line: 3, side: .right, body: "Check for nil"),
                                              .init(path: "b.swift", line: 9, side: .right, body: "nit: rename")])
        earlier.handled = [earlier.comments[1].id]
        let text = ClaudeReview.priorFindings(earlier, headChanged: true)
        // A list not to repeat, never "put the still-open ones back": that re-posts every ignored nit.
        XCTAssertTrue(text.contains("Do not raise any of these points again"))
        XCTAssertFalse(text.contains("still open"))
        XCTAssertTrue(text.contains("a.swift:3: Check for nil"))
        XCTAssertTrue(text.contains("b.swift:9: nit: rename"))
        XCTAssertTrue(text.contains("risk (high) in a.swift: Token leaks into logs"))
    }

    func testCleanEarlierReviewAsksForNoNewPointsOnUnchangedCode() {
        let clean = ClaudeReview(summary: "fine", verdict: "approve", risks: [], comments: [])
        XCTAssertTrue(ClaudeReview.priorFindings(clean, headChanged: true).contains("only at what changed"))
        XCTAssertTrue(ClaudeReview.priorFindings(clean, headChanged: false).contains("keep it that way"))
    }

    func testPromptsAskForEverythingInOnePass() {
        XCTAssertTrue(ClaudeReview.codeReviewPrompt(for: .sample).contains("in one pass"))
    }

    func testReReviewsOnlyRaiseBlockersAndMayComeBackClean() {
        for prompt in [ClaudeReview.prompt(for: .sample, files: [], hasCheckout: false, focus: nil, followUp: true),
                       ClaudeReview.codeReviewPrompt(for: .sample, followUp: true)] {
            XCTAssertFalse(prompt.contains("in one pass"))
            XCTAssertTrue(prompt.contains("would block the merge"))
            XCTAssertTrue(prompt.contains("nothing blocking"))
        }
        XCTAssertFalse(ClaudeReview.prompt(for: .sample, files: [], hasCheckout: false, focus: nil).contains("would block the merge"))
    }
}

final class NotificationTests: XCTestCase {
    private func make(_ type: String, _ subject: String?, reason: String = "mention", repoURL: String = "https://github.com/o/r") -> GHNotification {
        GHNotification(threadID: "1", accountID: "github.com/me", unread: true, reason: reason, updatedAt: .now, title: "t",
                       type: type, repo: "o/r", repoURL: URL(string: repoURL), subjectURL: subject.flatMap(URL.init(string:)))
    }

    func testPullRequestAndIssuePages() {
        let pr = make("PullRequest", "https://api.github.com/repos/o/r/pulls/12")
        XCTAssertEqual(pr.number, 12)
        XCTAssertTrue(pr.isPullRequest)
        XCTAssertEqual(pr.webURL?.absoluteString, "https://github.com/o/r/pull/12")
        let issue = make("Issue", "https://ghe.example.com/api/v3/repos/o/r/issues/4", repoURL: "https://ghe.example.com/o/r")
        XCTAssertEqual(issue.webURL?.absoluteString, "https://ghe.example.com/o/r/issues/4")
    }

    func testOtherKindsFallBackSensibly() {
        XCTAssertEqual(make("Commit", "https://api.github.com/repos/o/r/commits/abc123").webURL?.absoluteString, "https://github.com/o/r/commit/abc123")
        XCTAssertEqual(make("Release", "https://api.github.com/repos/o/r/releases/9").webURL?.absoluteString, "https://github.com/o/r/releases")
        XCTAssertEqual(make("Discussion", nil).webURL?.absoluteString, "https://github.com/o/r/discussions")
        XCTAssertNil(make("Release", "https://api.github.com/repos/o/r/releases/9").number)
    }

    func testBannersOnlyForTalkAimedAtYou() {
        XCTAssertTrue(make("Issue", nil, reason: "mention").deservesBanner)
        XCTAssertTrue(make("Issue", nil, reason: "comment").deservesBanner)
        XCTAssertFalse(make("PullRequest", nil, reason: "review_requested").deservesBanner)
        XCTAssertFalse(make("CheckSuite", nil, reason: "ci_activity").deservesBanner)
        XCTAssertFalse(make("Issue", nil, reason: "subscribed").deservesBanner)
    }
}

final class ReviewCheckoutTests: XCTestCase {
    func testPromptsSayTheFolderIsThePullRequest() {
        let atHead = ClaudeReview.prompt(for: .sample, files: [], hasCheckout: true, atHead: true, focus: nil)
        XCTAssertTrue(atHead.contains(ClaudeReview.checkoutNote))
        XCTAssertFalse(atHead.contains("different commit"))
        XCTAssertTrue(ClaudeReview.prompt(for: .sample, files: [], hasCheckout: true, focus: nil).contains("different commit"))
        XCTAssertTrue(ClaudeReview.codeReviewPrompt(for: .sample, atHead: true).contains(ClaudeReview.checkoutNote))
        XCTAssertFalse(ClaudeReview.codeReviewPrompt(for: .sample).contains(ClaudeReview.checkoutNote))
    }

    /// A clone on main gets a detached checkout of the PR's head (fetched from
    /// pull/<n>/head, as on GitHub) without its own branch or files changing.
    func testChecksOutThePullRequestHeadAndRemovesIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-checkout-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let origin = root + "/origin", clone = root + "/clone"
        func git(_ args: String...) throws { try Git.run(args) }
        try FileManager.default.createDirectory(atPath: origin, withIntermediateDirectories: true)
        try git("-C", origin, "init", "--quiet", "-b", "main")
        try git("-C", origin, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "--quiet", "--allow-empty", "-m", "base")
        try git("clone", "--quiet", origin, clone)
        try git("-C", origin, "checkout", "--quiet", "-b", "feature")
        try "added by the PR\n".write(toFile: origin + "/new.txt", atomically: true, encoding: .utf8)
        try git("-C", origin, "add", "new.txt")
        try git("-C", origin, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "--quiet", "-m", "pr")
        try git("-C", origin, "update-ref", "refs/pull/7/head", "feature")
        let sha = try Git.run(["-C", origin, "rev-parse", "feature"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let path = ReviewCheckout.newPath(repo: "o/repo", number: 7)
        try ReviewCheckout.add(clone: clone, number: 7, sha: sha, at: path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/new.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: clone + "/new.txt"))
        XCTAssertEqual(try Git.run(["-C", clone, "branch", "--show-current"]).trimmingCharacters(in: .whitespacesAndNewlines), "main")
        XCTAssertEqual(ReviewCheckout.leftovers(of: clone), [path])

        ReviewCheckout.remove(path, clone: clone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(ReviewCheckout.leftovers(of: clone), [])
    }
}

final class GitHubErrorMessageTests: XCTestCase {
    func testUnprocessableEntityShowsTheReason() {
        let strings = #"{"message":"Unprocessable Entity","errors":["Review Can not approve your own pull request"],"status":"422"}"#
        XCTAssertEqual(GitHubClient.message(in: Data(strings.utf8)),
                       "Unprocessable Entity: Review Can not approve your own pull request")
        let objects = #"{"message":"Validation Failed","errors":[{"resource":"PullRequestReview","code":"custom","message":"User can only have one pending review per pull request"},{"resource":"Issue","field":"title","code":"missing_field"}]}"#
        XCTAssertEqual(GitHubClient.message(in: Data(objects.utf8)),
                       "Validation Failed: User can only have one pending review per pull request; Issue title missing_field")
        XCTAssertEqual(GitHubClient.message(in: Data(#"{"message":"Not Found"}"#.utf8)), "Not Found")
    }
}

final class DraftPlacementTests: XCTestCase {
    private func file(_ name: String, _ patch: String?) throws -> PRFile {
        var json: [String: Any] = ["filename": name, "status": "modified", "additions": 1, "deletions": 1]
        if let patch { json["patch"] = patch }
        return try JSONDecoder().decode(PRFile.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testLinesOnEachSide() {
        let patch = "@@ -10,3 +10,4 @@ func x\n a\n-b\n+c\n+d\n e\n\\ No newline at end of file"
        XCTAssertEqual(DraftPlacement.lines(in: patch, side: .right), [10, 11, 12, 13])
        XCTAssertEqual(DraftPlacement.lines(in: patch, side: .left), [10, 11, 12])
    }

    func testFilesOutsideTheDiffGoLoose() throws {
        let files = [try file("src/app.ts", "@@ -1,2 +1,2 @@\n a\n-b\n+c"), try file("big.bin", nil)]
        let drafts = [
            DraftComment(path: "src/app.ts", line: 2, side: .right, body: "ok"),
            DraftComment(path: "./src/app.ts", line: 1, side: .right, body: "prefixed"),
            DraftComment(path: "src/app.ts", line: 40, side: .right, body: "line outside"),
            DraftComment(path: "src/other.ts", line: 1, side: .right, body: "not changed"),
            DraftComment(path: "big.bin", line: 7, side: .right, body: "no patch"),
        ]
        let result = DraftPlacement.place(drafts, in: files)
        XCTAssertEqual(result.placed.map(\.body), ["ok", "prefixed", "no patch"])
        XCTAssertEqual(result.placed[1].path, "src/app.ts")
        XCTAssertEqual(result.loose.map(\.body), ["line outside", "not changed"])
    }
}

final class SnapshotCacheTests: XCTestCase {
    func testRoundTripAndVersion() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)/snapshots.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let cache = SnapshotCache(file: file)
        XCTAssertTrue(cache.load().snapshots.isEmpty)

        let pr = PullRequest(nodeID: "PR_1", number: 7, title: "Fix", body: "", url: URL(string: "https://github.com/o/r/pull/7")!,
                             repo: "o/r", author: "someone", authorAvatar: nil, isDraft: false,
                             createdAt: Date(timeIntervalSince1970: 1_700_000_000), updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
                             additions: 1, deletions: 2, changedFiles: 1, reviewDecision: .reviewRequired, mergeable: .mergeable,
                             checks: .success, headRef: "fix", baseRef: "main", lane: .reviewRequested, accountID: "github.com/a",
                             linkedIssues: [], myReview: .commented)
        let snap = Snapshot(login: "a", avatar: nil, reviewRequests: [pr], reviewed: [], mine: [], assignedIssues: [], createdIssues: [],
                            repos: [Repo(nameWithOwner: "o/r", defaultBranch: "main", pushedAt: nil, accountID: "github.com/a")])
        cache.save(["github.com/a": snap, "github.com/b": snap], order: ["github.com/b", "github.com/a"])
        XCTAssertEqual(cache.load().order, ["github.com/b", "github.com/a"])
        let back = try XCTUnwrap(cache.load().snapshots["github.com/a"])
        XCTAssertEqual(back.reviewRequests, [pr])
        XCTAssertEqual(back.repos.first?.nameWithOwner, "o/r")

        // A file from another version is ignored.
        let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"version\":1", with: "\"version\":0")
        try text.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(cache.load().snapshots.isEmpty)
    }
}
