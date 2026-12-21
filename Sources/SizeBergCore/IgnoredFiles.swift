import CryptoKit
import Foundation

/// A file or folder git ignores that deleting a worktree would take with it.
public struct IgnoredFile: Sendable, Equatable {
    /// Relative to the worktree; a folder ends in "/".
    public var path: String
    /// A `.env` file or a key, which may hold a secret that exists nowhere else.
    public var looksSecret: Bool
}

/// `git worktree remove` refuses uncommitted and untracked files, but deletes files git ignores
/// without a word: a `.env`, local settings, notes. This lists the ones that would really be lost.
///
/// Left out, file by file, so a folder counts only when something inside it would be lost:
/// - rebuildable data: the names `Classifier` knows, Flox's cache, tool output like `.husky/_` and `.trunk`;
/// - compiled binaries (Mach-O, ELF), which a build writes again;
/// - files whose content git already has in the worktree's HEAD, like a `.env` copied from `.env.example`;
/// - files identical to the main checkout's copy at the same path, which the main checkout keeps.
///
/// On one machine these took the stale worktrees auto cleanup may delete from 5 of 98 to 83 of 93.
public enum IgnoredFiles {
    /// Tool output and caches that git ignores and a tool writes again.
    static let rebuildableNames: Set<String> = [".husky", ".trunk", ".import_linter_cache", "out", "generated", ".workers"]
    /// `next-env.d.ts` is written by every `next dev`.
    static let rebuildableSuffixes = [".tsbuildinfo", ".log", "/junit.xml", "/CACHEDIR.TAG", "/next-env.d.ts"]
    /// Watchman drops cookie files to sync with the file system and removes them, not always.
    static let rebuildablePrefixes = [".watchman-cookie-"]
    /// Bigger files are not hashed to look them up in git; they count as lost.
    static let largestHashedFile = 64 * 1024 * 1024

    public static func lost(in worktree: String, mainCheckout: String?) -> [IgnoredFile]? {
        guard let git = Shell.find("git") else { return nil }
        let result = Shell.run(git, ["-C", worktree, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"], timeout: 60)
        guard result.status == 0, !result.timedOut else { return nil }
        let entries = result.output.split(separator: "\0").map(String.init)
        // --directory names a folder once; drop anything listed inside a folder that is listed too.
        let folders = entries.filter { $0.hasSuffix("/") }
        let top = entries.filter { entry in !folders.contains { $0 != entry && entry.hasPrefix($0) } }
        let checker = Checker(git: git, worktree: worktree, mainCheckout: mainCheckout)
        return top.filter { checker.wouldLose($0) }
            .map { IgnoredFile(path: $0, looksSecret: looksSecret($0)) }
    }

    static func isRebuildable(_ path: String) -> Bool {
        if path.hasPrefix(".flox/cache") || path.hasPrefix(".flox/log") || path.hasPrefix(".flox/run") {
            return true
        }
        let parts = path.split(separator: "/").map(String.init)
        let known = Classifier.dependencyNames.union(Classifier.buildNames).union(Classifier.cacheNames).union(rebuildableNames)
        if parts.contains(where: known.contains) || parts.last == "target" {
            return true
        }
        if let name = parts.last, rebuildablePrefixes.contains(where: name.hasPrefix) {
            return true
        }
        return rebuildableSuffixes.contains { ("/" + path).hasSuffix($0) }
    }

    /// Mach-O (thin and universal) and ELF executables, libraries and objects. Universal Mach-O shares its
    /// magic with Java class files, which are build output too.
    static func isCompiled(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        let magics: [[UInt8]] = [
            [0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF], [0xCE, 0xFA, 0xED, 0xFE], [0xCF, 0xFA, 0xED, 0xFE],
            [0xCA, 0xFE, 0xBA, 0xBE], [0xCA, 0xFE, 0xBA, 0xBF], [0x7F, 0x45, 0x4C, 0x46],
        ]
        return magics.contains(Array(head))
    }

    /// The id git gives a file's content, in the repository's hash (SHA-1, or SHA-256 when `oidLength` is 64).
    static func blobID(of data: Data, oidLength: Int) -> String {
        var blob = Data("blob \(data.count)\0".utf8)
        blob.append(data)
        if oidLength == 64 {
            return SHA256.hash(data: blob).map { String(format: "%02x", $0) }.joined()
        }
        return Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined()
    }

    static func looksSecret(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name == ".env" || name.hasPrefix(".env.") || [".key", ".pem", ".p12"].contains { name.hasSuffix($0) }
    }

    /// Checks one worktree's ignored entries, and reads the blob ids in its HEAD only when a file needs them.
    private final class Checker {
        let git: String
        let worktree: String
        let mainCheckout: String?
        /// Nil when git could not list them; then nothing counts as already in git.
        lazy var headBlobs: Set<String>? = loadHeadBlobs()

        init(git: String, worktree: String, mainCheckout: String?) {
            self.git = git
            self.worktree = worktree
            self.mainCheckout = mainCheckout
        }

        /// A folder would be lost when any file inside it would; an empty folder holds nothing to lose.
        /// Only regular files hold content: deleting a link leaves what it points to, and a pipe or a
        /// socket holds nothing (opening a pipe would also wait for a writer). Anything that cannot be
        /// read counts as lost.
        func wouldLose(_ path: String) -> Bool {
            if isRebuildable(path) {
                return false
            }
            let full = worktree + "/" + path
            guard let type = try? FileManager.default.attributesOfItem(atPath: full)[.type] as? FileAttributeType else {
                return true
            }
            switch type {
            case .typeDirectory:
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: full) else { return true }
                let folder = path.hasSuffix("/") ? path : path + "/"
                return names.contains { wouldLose(folder + $0) }
            case .typeRegular:
                return wouldLoseFile(path)
            default:
                return false
            }
        }

        private func wouldLoseFile(_ path: String) -> Bool {
            let url = URL(fileURLWithPath: worktree + "/" + path)
            if isCompiled(url) || isInHead(url) {
                return false
            }
            guard let mainCheckout else { return true }
            return !FileManager.default.contentsEqual(atPath: url.path, andPath: mainCheckout + "/" + path)
        }

        private func isInHead(_ url: URL) -> Bool {
            guard let headBlobs, let oidLength = headBlobs.first?.count else { return false }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
            guard size <= largestHashedFile, let data = try? Data(contentsOf: url) else { return false }
            return headBlobs.contains(blobID(of: data, oidLength: oidLength))
        }

        /// `ls-tree -r -z` prints "<mode> <type> <id>\t<path>" for each file.
        private func loadHeadBlobs() -> Set<String>? {
            let result = Shell.run(git, ["-C", worktree, "ls-tree", "-r", "-z", "HEAD"], timeout: 60)
            guard result.status == 0, !result.timedOut else { return nil }
            var ids = Set<String>()
            for entry in result.output.split(separator: "\0") {
                let fields = entry.prefix { $0 != "\t" }.split(separator: " ")
                if fields.count == 3, fields[1] == "blob" {
                    ids.insert(String(fields[2]))
                }
            }
            return ids
        }
    }
}
