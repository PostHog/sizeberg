import Darwin
import Foundation

/// What tools leave in the temp folders (`/private/tmp` and `$TMPDIR`) and in `~/.cache`.
///
/// - A leftover is a temp folder with a generated name, like Python's `tmpk3x_9a1b` or mktemp's
///   `tmp.Ab12Cd34`. A run that is killed or crashes never removes it. Leftovers with the same name
///   prefix come from the same tool, so they make one item.
/// - A tool cache is a folder marked with `CACHEDIR.TAG`, the marker Cargo writes into every target
///   folder. A tool that gives each run a target folder of its own fills the disk with them.
/// - Everything else of this user in the temp folders is shown for its size only.
/// - Other folders in `~/.cache` are run output, checkouts and virtualenvs that agents put there. They
///   wait `cacheFolderQuietTime`: a tool may use its folder there only once a week.
///
/// A folder stays when a process works in it or has a file open there, when it or a file directly
/// in it changed within `quietTime`, or when it holds a socket, which belongs to a running service.
/// Delete also keeps a folder that holds git data.
struct TempLeftovers {
    static let quietTime: TimeInterval = 6 * 60 * 60
    static let cacheFolderQuietTime: TimeInterval = 7 * 24 * 60 * 60

    struct Leftover: Equatable {
        var prefix: String
        var paths: [String]
    }

    /// A tool cache, or a folder in `~/.cache` without a cache marker, with what keeps it.
    struct Folder: Equatable {
        var path: String
        /// The process that uses it, like "pid 123, cargo".
        var holder: String?
        var isQuiet: Bool
        var holdsSocket = false

        var canDelete: Bool { isQuiet && holder == nil && !holdsSocket }
    }

    struct Found: Equatable {
        var leftovers: [Leftover] = []
        var toolCaches: [Folder] = []
        /// Whether one holds git data is known only after the walk.
        var cacheFolders: [Folder] = []
        /// Folders of this user in each temp root that are neither, keyed by root.
        var other: [String: [String]] = [:]
    }

    let tempRoots: [String]
    let cacheRoot: String
    let now: Date
    /// Auto cleanup asks for a longer wait than the list does. Zero keeps each folder's own wait.
    let minimumQuietTime: TimeInterval

    init(tempRoots: [String] = ["/private/tmp", realPath(NSTemporaryDirectory())],
         cacheRoot: String = NSHomeDirectory() + "/.cache",
         now: Date = Date(),
         minimumQuietTime: TimeInterval = 0) {
        self.minimumQuietTime = minimumQuietTime
        // TMPDIR can be /tmp itself, or a folder inside it. A root inside another one is covered by it.
        let resolved = tempRoots.map(realPath).reduce(into: [String]()) { roots, root in
            if !roots.contains(root) { roots.append(root) }
        }
        self.tempRoots = resolved.filter { root in !resolved.contains { root.hasPrefix($0 + "/") } }
        self.cacheRoot = realPath(cacheRoot)
        self.now = now
    }

    var roots: [String] { tempRoots + [cacheRoot] }

    /// `claimed` are folders other items measure already, like the uv cache, and `inUse` comes from
    /// `AgentActivity.pathsInUse`.
    func find(claimed: [String], inUse: [AgentActivity.ProcessFolder]) -> Found {
        var found = Found()
        var leftovers: [String: [String]] = [:]
        let isClaimed = { (path: String) in
            claimed.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
        }
        for root in roots {
            let isTemp = root != cacheRoot
            for name in Self.children(of: root) {
                let path = root + "/" + name
                guard Self.isOwnFolder(path), !isClaimed(path), name != "claude-\(getuid())" else { continue }
                let holder = Self.holder(of: path, in: inUse)
                if FileManager.default.fileExists(atPath: path + "/CACHEDIR.TAG") {
                    found.toolCaches.append(Folder(path: path, holder: holder, isQuiet: isQuiet(path), holdsSocket: Self.holdsSocket(path)))
                    continue
                }
                guard isTemp else {
                    found.cacheFolders.append(Folder(path: path, holder: holder, isQuiet: isQuiet(path, for: Self.cacheFolderQuietTime),
                                                          holdsSocket: Self.holdsSocket(path)))
                    continue
                }
                let quiet = isQuiet(path)
                // Git data is checked right before deleting, in `reasonToSkip`: the check reads the whole folder.
                if let prefix = Self.generatedPrefix(name), holder == nil, quiet, !Self.holdsSocket(path) {
                    leftovers[prefix, default: []].append(path)
                } else {
                    found.other[root, default: []].append(path)
                }
            }
        }
        found.leftovers = leftovers.map { Leftover(prefix: $0.key, paths: $0.value) }
            .sorted { ($0.paths.count, $1.prefix) > ($1.paths.count, $0.prefix) }
        return found
    }

    /// The fixed part of a generated folder name, or nil when the name does not look generated.
    static func generatedPrefix(_ name: String) -> String? {
        // Python's tempfile: the prefix, then 8 characters from a-z, 0-9 and _. A suffix of letters only
        // reads like a word and one of digits only like a date, so both a letter and a digit or _ are required.
        let pythonCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
        if name.count > 8 {
            let suffix = name.suffix(8)
            let prefix = String(name.dropLast(8))
            let separated = prefix == "tmp" || (prefix.last.map { "-_.".contains($0) } ?? false)
            if separated, suffix.allSatisfy(pythonCharacters.contains), suffix.contains(where: \.isLetter), suffix.contains(where: { $0.isNumber || $0 == "_" }) {
                return prefix
            }
        }
        // mktemp: the template, a dot, then at least 6 random letters and digits. A template with a
        // dot of its own, like com.vendor.app, belongs to an app that cleans up after itself, and so does
        // the folder macOS makes for a safe save.
        if let dot = name.lastIndex(of: "."), dot != name.startIndex, !name[..<dot].contains("."), name[..<dot] != "TemporaryDirectory" {
            let suffix = name[name.index(after: dot)...]
            // Digits only read like a date or a version, so a letter is required too.
            let mixed = suffix.contains(where: \.isUppercase) && suffix.contains(where: \.isLowercase)
            let random = suffix.contains(where: \.isLetter) && (suffix.contains(where: \.isNumber) || mixed)
            if suffix.count >= 6, suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), random {
                return String(name[...dot])
            }
        }
        return nil
    }

    /// Checks the folders again right before they are deleted: the scan may be hours old.
    func reasonToSkip(_ folders: [String]) -> String? {
        let reasons = reasonsToSkip(folders)
        return folders.lazy.compactMap { reasons[$0] }.first
    }

    /// Why each folder stays, with one look at the process table for all of them. A folder missing from
    /// the result can go; one that is gone already is left out.
    func reasonsToSkip(_ folders: [String]) -> [String: String] {
        let existing = folders.filter { FileManager.default.fileExists(atPath: $0) }
        let inUse = AgentActivity.pathsInUse(under: existing)
        var reasons: [String: String] = [:]
        for folder in existing {
            reasons[folder] = reasonToSkip(folder, inUse: inUse)
        }
        return reasons
    }

    private func reasonToSkip(_ folder: String, inUse: [AgentActivity.ProcessFolder]) -> String? {
        let name = (folder as NSString).lastPathComponent
        guard roots.contains((folder as NSString).deletingLastPathComponent), Self.isOwnFolder(folder) else {
            return "\(name) is not a temp or cache folder of yours."
        }
        if let holder = Self.holder(of: folder, in: inUse) {
            return "A running process uses \(name) (\(holder))."
        }
        let quietTime = quietTime(for: folder)
        if !isQuiet(folder, for: quietTime) {
            return "\(name) changed since the scan."
        }
        if let reason = activityDeepInside(folder, quietTime: quietTime) {
            return "\(name) \(reason)."
        }
        if holdsGitData(folder) {
            return "\(name) holds a git repository now."
        }
        return nil
    }

    /// The scan looks only at the folder and the files directly in it. Right before deleting, every file
    /// counts: a tool can rewrite `out/result.json` without changing either folder, and a service can
    /// listen on a socket deep inside.
    private func activityDeepInside(_ folder: String, quietTime: TimeInterval) -> String? {
        guard let entries = FileManager.default.enumerator(atPath: folder) else { return nil }
        let cutoff = now.timeIntervalSince1970 - quietTime
        while let entry = entries.nextObject() as? String {
            var info = stat()
            guard lstat(folder + "/" + entry, &info) == 0 else { continue }
            if (info.st_mode & S_IFMT) == S_IFSOCK {
                return "holds a socket, so a service may use it"
            }
            if TimeInterval(info.st_mtimespec.tv_sec) > cutoff {
                return "changed since the scan"
            }
        }
        return nil
    }

    static func holder(of folder: String, in inUse: [AgentActivity.ProcessFolder]) -> String? {
        inUse.first { $0.folder == folder || $0.folder.hasPrefix(folder + "/") }.map { "pid \($0.pid), \($0.name)" }
    }

    /// Folders in `~/.cache` without a cache marker wait longer than temp folders and tool caches.
    private func quietTime(for folder: String) -> TimeInterval {
        let inCacheRoot = (folder as NSString).deletingLastPathComponent == cacheRoot
        let tagged = FileManager.default.fileExists(atPath: folder + "/CACHEDIR.TAG")
        return max(inCacheRoot && !tagged ? Self.cacheFolderQuietTime : Self.quietTime, minimumQuietTime)
    }

    /// The folder and the files directly in it, since writing into a subfolder does not change the folder itself.
    private func isQuiet(_ folder: String, for quietTime: TimeInterval = TempLeftovers.quietTime) -> Bool {
        let entries = [folder] + Self.children(of: folder).map { folder + "/" + $0 }
        return entries.allSatisfy { path in
            var info = stat()
            guard lstat(path, &info) == 0 else { return true }
            return now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec) >= quietTime
        }
    }

    private static func holdsSocket(_ folder: String) -> Bool {
        children(of: folder).contains { name in
            var info = stat()
            return lstat(folder + "/" + name, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK
        }
    }

    /// A real folder, not a symbolic link, owned by this user. The temp folders are shared by every account.
    private static func isOwnFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
    }

    private static func children(of folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }
}
