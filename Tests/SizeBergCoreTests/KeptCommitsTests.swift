import Foundation
@testable import SizeBergCore
import Testing

/// `git worktree remove` keeps the branch, so unpushed commits on a branch survive it. Commits on a
/// detached HEAD are on no branch and go with the worktree.
struct KeptCommitsTests {
    private static func git(_ arguments: [String], in directory: URL) throws {
        let result = Shell.run(Shell.find("git") ?? "/usr/bin/git", ["-C", directory.path, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments, mergeErrors: true)
        try #require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
    }

    private static func commit(_ file: String, in directory: URL) throws {
        try Data("\(file)\n".utf8).write(to: directory.appendingPathComponent(file))
        try git(["add", file], in: directory)
        try git(["commit", "-m", "add \(file)"], in: directory)
    }

    @Test func unpushedCommitsOnABranchAreKeptAndDetachedOnesAreNot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        let onBranch = root.appendingPathComponent("on-branch")
        let detached = root.appendingPathComponent("detached")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Self.git(["init", "-b", "main"], in: repo)
        try Self.commit("a.txt", in: repo)
        try Self.git(["worktree", "add", "-b", "topic", onBranch.path], in: repo)
        try Self.commit("b.txt", in: onBranch)
        try Self.git(["worktree", "add", "--detach", detached.path], in: repo)
        try Self.commit("c.txt", in: detached)
        let gitPath = try #require(Shell.find("git"))

        // No remote at all, so both have unpushed commits.
        #expect(GitInspector.hasUnpushedCommits(at: onBranch.path, git: gitPath))
        #expect(GitInspector.hasUnpushedCommits(at: detached.path, git: gitPath))
        #expect(!GitInspector.hasCommitsOnNoBranch(at: onBranch.path, git: gitPath))
        #expect(GitInspector.hasCommitsOnNoBranch(at: detached.path, git: gitPath))

        // Removing the worktree keeps the branch and its commit.
        try Self.git(["worktree", "remove", onBranch.path], in: repo)
        try Self.git(["rev-parse", "--verify", "topic:b.txt"], in: repo)
    }

    @Test func unpushedCommitsOnABranchAreNotLocalWork() {
        var info = GitInfo(
            repoPath: "/repo", branch: "topic", headDate: nil, lastActive: nil, upstreamGone: false,
            mergedIntoDefault: false, hasUncommittedChanges: false, hasUnpushedCommits: true, status: .stale
        )
        info.hasCommitsOnNoBranch = false
        #expect(!info.hasLocalWork)
        info.hasCommitsOnNoBranch = true
        #expect(info.hasLocalWork)
        // A report from before the branch check falls back to unpushed commits.
        info.hasCommitsOnNoBranch = nil
        #expect(info.hasLocalWork)
    }
}
