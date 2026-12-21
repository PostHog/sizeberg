import Foundation
@testable import SizeBergCore
import Testing

/// The scan can be minutes old when a cleanup runs. A worktree that gained work since then must survive.
struct CleanupRunnerTests {
    private static func git(_ arguments: [String], in directory: URL) throws {
        let result = Shell.run(Shell.find("git") ?? "/usr/bin/git", ["-C", directory.path] + arguments, mergeErrors: true)
        try #require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
    }

    /// A clone of a bare remote with one pushed commit, and a worktree at that commit.
    private static func repoWithWorktree() throws -> (root: URL, repo: URL, worktree: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString)")
        let remote = root.appendingPathComponent("remote.git")
        let repo = root.appendingPathComponent("repo")
        let worktree = root.appendingPathComponent("worktree")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try git(["init", "--bare", "-b", "main"], in: remote)
        try git(["clone", remote.path, repo.path], in: root)
        try Data("hello\n".utf8).write(to: repo.appendingPathComponent("file.txt"))
        try git(["add", "file.txt"], in: repo)
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-m", "first"], in: repo)
        try git(["push", "origin", "main"], in: repo)
        try git(["worktree", "add", "-b", "topic", worktree.path, "origin/main"], in: repo)
        return (root, repo, worktree)
    }

    private static func step(repo: URL, worktree: URL) -> CleanupStep {
        CleanupStep(
            groupIDs: [0], name: "topic", kind: .worktree, path: worktree.path,
            command: "git -C \(shellQuote(repo.path)) worktree remove \(shellQuote(worktree.path))", expectedBytes: 0
        )
    }

    @Test func cleanWorktreeIsRemoved() throws {
        let (root, repo, worktree) = try Self.repoWithWorktree()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(CleanupRunner.run(Self.step(repo: repo, worktree: worktree)) == .done)
        #expect(!FileManager.default.fileExists(atPath: worktree.path))
    }

    /// status.showUntrackedFiles=no hides a new file from a plain git status, and git worktree remove then deletes it.
    @Test(arguments: [false, true]) func worktreeWithNewWorkIsSkipped(hidesUntrackedFiles: Bool) throws {
        let (root, repo, worktree) = try Self.repoWithWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        if hidesUntrackedFiles {
            try Self.git(["config", "status.showUntrackedFiles", "no"], in: repo)
        }
        try Data("not committed\n".utf8).write(to: worktree.appendingPathComponent("draft.txt"))

        #expect(CleanupRunner.run(Self.step(repo: repo, worktree: worktree)) == .skipped("Has uncommitted changes now."))
        #expect(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("draft.txt").path))
    }

    /// Agent tools link node_modules into each worktree. The link is no work to keep, and its target must survive.
    @Test func worktreeWithOnlyUntrackedLinksIsRemoved() throws {
        let (root, repo, worktree) = try Self.repoWithWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try Data("kept\n".utf8).write(to: shared.appendingPathComponent("package.json"))
        try FileManager.default.createSymbolicLink(at: worktree.appendingPathComponent("node_modules"), withDestinationURL: shared)

        #expect(CleanupRunner.run(Self.step(repo: repo, worktree: worktree)) == .done)
        #expect(!FileManager.default.fileExists(atPath: worktree.path))
        #expect(FileManager.default.fileExists(atPath: shared.appendingPathComponent("package.json").path))
    }

    /// A plain git status writes refreshed stat info back to the index, and the index mtime is what
    /// lastActive reads. Checking a quiet worktree for changes must not make it look active.
    @Test func changeCheckKeepsTheIndexUntouched() throws {
        let (root, repo, worktree) = try Self.repoWithWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = repo.appendingPathComponent(".git/worktrees/worktree/index").path
        let quiet = Date(timeIntervalSinceNow: -10 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: worktree.appendingPathComponent("file.txt").path)
        try FileManager.default.setAttributes([.modificationDate: quiet], ofItemAtPath: index)

        #expect(!GitInspector.hasUncommittedChanges(at: worktree.path, git: Shell.find("git") ?? "/usr/bin/git"))
        let after = try FileManager.default.attributesOfItem(atPath: index)[.modificationDate] as? Date
        #expect(after == quiet)
    }

    /// A trim deletes rebuildable folders from a checkout that stays. A committed dist folder must survive it.
    /// Also when the item is a plain folder that holds the repository, which git cannot be asked about.
    @Test(arguments: [false, true]) func trimKeepsFoldersThatHoldTrackedFiles(fromPlainFolder: Bool) throws {
        let (root, repo, _) = try Self.repoWithWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        let dist = repo.appendingPathComponent("dist")
        let modules = repo.appendingPathComponent("node_modules")
        for folder in [dist, modules] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("built\n".utf8).write(to: folder.appendingPathComponent("index.js"))
        }
        try Self.git(["add", "dist"], in: repo)
        try Self.git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-m", "ship dist"], in: repo)
        let folders = [dist.path, modules.path]
        let step = CleanupStep(
            groupIDs: [0], name: "repo", kind: fromPlainFolder ? .project : .mainCheckout, path: fromPlainFolder ? root.path : repo.path,
            command: CleanupRunner.trimCommand(folders), expectedBytes: 0, isTrim: true, folders: folders
        )

        #expect(CleanupRunner.run(step) == .partlyDone("Kept 1 of 2 folders: they are gone or hold files git tracks."))
        #expect(FileManager.default.fileExists(atPath: dist.appendingPathComponent("index.js").path))
        #expect(!FileManager.default.fileExists(atPath: modules.path))
    }

    /// Missing worktrees of one repository share one prune command. Every one of them must stay in the plan.
    @Test func itemsSharingACommandStayInThePlan() {
        let groups = (0..<3).map { id in
            GroupReport(
                id: id, kind: .worktree, name: "gone-\(id)", paths: ["/repo/gone-\(id)"], git: nil, buckets: [],
                apparentBytes: 0, privateBytes: 0, freeableAloneBytes: 0, selectable: true,
                cleanupCommand: "git -C '/repo' worktree prune", note: nil
            )
        }
        let report = Report(
            scannedAt: Date(), durationSeconds: 1, roots: [], fileCount: 0, errorCount: 0,
            volume: VolumeInfo(totalBytes: 0, freeBytes: 0, availableForImportantUsageBytes: nil),
            localSnapshots: [], groups: groups, sharedSets: []
        )

        let plan = CleanupRunner.plan(for: report, selection: [0, 1, 2])

        #expect(plan.steps.count == 1)
        #expect(plan.steps.first?.groupIDs == [0, 1, 2])
        #expect(plan.manual.isEmpty)
    }

    /// Build output chosen with a worktree that is deleted anyway: the worktree must not also be trimmed,
    /// and its build output must count once.
    @Test func buildOutputSkipsItemsThatAreDeleted() {
        let groups = (0..<2).map { id in
            GroupReport(
                id: id, kind: .worktree, name: "tree-\(id)", paths: ["/repo/tree-\(id)"], git: nil,
                buckets: [BucketReport(
                    kind: .buildOutput, apparentBytes: 300, privateBytes: 300, freeableAloneBytes: 300, fileCount: 1,
                    folders: [BuildFolder(path: "/repo/tree-\(id)/dist", bytes: 300)]
                )],
                apparentBytes: 1_000, privateBytes: 1_000, freeableAloneBytes: 1_000, selectable: true,
                cleanupCommand: "git -C '/repo' worktree remove '/repo/tree-\(id)'", note: nil
            )
        }
        let report = Report(
            scannedAt: Date(), durationSeconds: 1, roots: [], fileCount: 0, errorCount: 0,
            volume: VolumeInfo(totalBytes: 0, freeBytes: 0, availableForImportantUsageBytes: nil),
            localSnapshots: [], groups: groups, sharedSets: []
        )
        let selection: Set<Int> = [0, Report.buildOutputID]

        let plan = CleanupRunner.plan(for: report, selection: selection)

        #expect(plan.steps.map(\.isTrim) == [false, true])
        #expect(plan.steps.last?.folders == ["/repo/tree-1/dist"])
        #expect(report.freeableBytes(selection: selection) == 1_300)
    }

    /// Flox keeps its Python venv inside .flox/cache. Deleting the cache must leave the venv.
    @Test func cacheFolderKeepsTheVenvInsideIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent(".flox/cache")
        for folder in ["venv/lib", "go-build"] {
            try FileManager.default.createDirectory(at: cache.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: cache.appendingPathComponent("upgrade-checks.json"))

        let folders = TrimFolder.excludingDependencies([
            TrimFolder(path: cache.path, kind: .caches),
            TrimFolder(path: cache.appendingPathComponent("venv").path, kind: .dependencies),
        ])

        #expect(folders.map(\.path) == ["go-build", "upgrade-checks.json"].map { cache.appendingPathComponent($0).path })
        #expect(folders.allSatisfy { $0.kind == .caches })
    }

    /// A big checkout has more build folders than one process takes as arguments, and Go's module
    /// cache is read-only. Both must still go, without crashing the app.
    @Test func trimRemovesThousandsOfFoldersAndReadOnlyOnes() throws {
        let (root, repo, _) = try Self.repoWithWorktree()
        defer {
            _ = Shell.run("/bin/chmod", ["-R", "u+w", root.path])
            try? FileManager.default.removeItem(at: root)
        }
        let folders = (0..<4_100).map { repo.appendingPathComponent("pkg\($0)/__pycache__") }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let module = repo.appendingPathComponent(".flox/cache/go/pkg/mod/example@v1")
        try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
        try Data("package example\n".utf8).write(to: module.appendingPathComponent("a.go"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: module.path)
        let paths = folders.map(\.path) + [repo.appendingPathComponent(".flox/cache/go").path]
        let step = CleanupStep(
            groupIDs: [0], name: "repo", kind: .mainCheckout, path: repo.path,
            command: CleanupRunner.trimCommand(paths), expectedBytes: 0, isTrim: true, folders: paths
        )

        #expect(CleanupRunner.run(step) == .done)
        #expect(paths.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
    }

    /// Deleting build output skips what is not worth it or not ours to delete: a committed dist,
    /// and the thousands of small __pycache__ folders. The number shrinks to match.
    @Test func buildOutputLeavesTrackedAndSmallFolders() {
        let big = BuildFolder(path: "/repo/.turbo", bytes: 8_000_000)
        let small = BuildFolder(path: "/repo/app/__pycache__", bytes: 100_000)
        let committed = BuildFolder(path: "/repo/.github/actions/x/dist", bytes: 1_900_000)

        let choice = BuildFolder.choose([big, small, committed], tracked: [committed.path], freeable: 10_000_000)

        #expect(choice.folders == [big])
        #expect(choice.freeBytes == 8_000_000)
        #expect(choice.small == [small])
        #expect(choice.trackedCount == 1)
    }

    /// A dev server, an editor or a shell in a folder leaves no git trace; deleting under it breaks it.
    @Test func folderWithAProcessInItIsSkipped() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        sleeper.currentDirectoryURL = folder.appendingPathComponent("src")
        try sleeper.run()
        defer { sleeper.terminate() }
        let step = CleanupStep(
            groupIDs: [0], name: "folder", kind: .project, path: folder.path,
            command: "rm -rf \(shellQuote(folder.path))", expectedBytes: 0
        )

        let outcome = CleanupRunner.run(step)

        #expect(outcome == .skipped("A running process is working in it (pid \(sleeper.processIdentifier), sleep)."))
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    /// git worktree remove deletes ignored files without asking. Only the ones that would really be
    /// lost count: not rebuildable, not compiled, not already in git, and not the same as the main
    /// checkout's copy. A folder counts only when a file inside it would be lost.
    @Test func ignoredFilesListOnlyWhatDeletingWouldLose() throws {
        let (root, repo, worktree) = try Self.repoWithWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        let write = { (folder: URL, path: String, data: Data) in
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let text = { (folder: URL, path: String, text: String) in try write(folder, path, Data(text.utf8)) }
        try text(worktree, ".gitignore", """
            .env*
            !*.example
            notes.md
            node_modules/
            .trunk/
            config.yml
            shared/
            old/
            empty/
            wheel-data/
            scratch/
            next-env.d.ts
            .watchman-cookie-*
            pipe
            link
            locked/

            """)
        // The main checkout keeps its copy.
        try text(worktree, ".env", "SHARED=1\n")
        try text(repo, ".env", "SHARED=1\n")
        try text(worktree, ".env.local", "ONLY_HERE=1\n")
        // Copies of what git has: a setup script's .env, and a build step's copy of a tracked doc.
        try text(worktree, ".env.dev", "FROM_TEMPLATE=1\n")
        try text(worktree, ".env.dev.example", "FROM_TEMPLATE=1\n")
        try text(worktree, "docs/guide.md", "how to\n")
        try text(worktree, "shared/guide.md", "how to\n")
        try text(worktree, "config.yml", "edited: true\n")
        try text(worktree, "config.yml.example", "edited: false\n")
        try text(worktree, "notes.md", "half a thought\n")
        try text(worktree, "node_modules/pkg/index.js", "x\n")
        try text(worktree, ".trunk/out/log", "x\n")
        // Left behind when a branch moved the code: only bytecode, or nothing at all.
        try text(worktree, "old/api/__pycache__/views.cpython-314.pyc", "x\n")
        try text(worktree, "old/target/debug/tool.d", "x\n")
        try FileManager.default.createDirectory(at: worktree.appendingPathComponent("empty/inner"), withIntermediateDirectories: true)
        try write(worktree, "wheel-data/platlib/tool/bin/tool", Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00]))
        try text(worktree, "scratch/__pycache__/a.pyc", "x\n")
        try text(worktree, "scratch/idea.py", "print('hi')\n")
        try text(worktree, "packages/web/next-env.d.ts", "/// <reference types=\"next\" />\n")
        try text(worktree, ".watchman-cookie-host-1-2", "")
        // A pipe holds nothing, and opening one would wait for a writer; a link leaves its target.
        #expect(mkfifo(worktree.appendingPathComponent("pipe").path, 0o644) == 0)
        try FileManager.default.createSymbolicLink(atPath: worktree.appendingPathComponent("link").path, withDestinationPath: "pipe")
        // A folder that cannot be read may hold anything.
        try text(worktree, "locked/inner/secret.txt", "x\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: worktree.appendingPathComponent("locked/inner").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worktree.appendingPathComponent("locked/inner").path) }
        try Self.git(["add", ".gitignore", ".env.dev.example", "config.yml.example", "docs/guide.md"], in: worktree)
        try Self.git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-m", "ignore"], in: worktree)

        let lost = try #require(IgnoredFiles.lost(in: worktree.path, mainCheckout: repo.path))

        #expect(lost == [
            IgnoredFile(path: ".env.local", looksSecret: true),
            IgnoredFile(path: "config.yml", looksSecret: false),
            IgnoredFile(path: "locked/", looksSecret: false),
            IgnoredFile(path: "notes.md", looksSecret: false),
            IgnoredFile(path: "scratch/", looksSecret: false),
        ])
    }
}
