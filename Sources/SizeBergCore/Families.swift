import Darwin
import Foundation

/// The groups that hold copies of some shared data, and whether a copy lives outside the scanned folders.
struct GroupSet: Hashable {
    /// Ascending, without repeats.
    let groups: [Int]
    let outside: Bool

    init(_ groups: [Int] = [], outside: Bool = false) {
        self.groups = Array(Set(groups)).sorted()
        self.outside = outside
    }

    /// The groups and the outside copy together, the way the report counts the holders of a set.
    var count: Int { groups.count + (outside ? 1 : 0) }
}

/// The group sets of one shard's families, numbered as they first appear. Set 0 is the empty set.
/// Every shard reads the groups in ascending order, so a family's groups join it in that order: each
/// set is an earlier set plus one higher group, and is stored as that pair. Millions of families share
/// a few thousand sets, and a family keeps a 4-byte number instead of the set itself. There is no limit
/// on the number of groups (a fixed 256-bit set made group 300 count as group 236).
final class GroupSetTable {
    private var parents: [UInt32] = [0]
    private var lastGroups: [Int32] = [-1]
    private var next: [UInt64: UInt32] = [:]

    /// The number of `set` with `group` added. `group` must be the highest group in `set` or higher:
    /// a family meets the same group once per file it has there.
    func adding(_ group: Int, to set: UInt32) -> UInt32 {
        if lastGroups[Int(set)] == Int32(group) {
            return set
        }
        let key = UInt64(set) << 32 | UInt64(UInt32(group))
        if let known = next[key] {
            return known
        }
        let index = UInt32(parents.count)
        parents.append(set)
        lastGroups.append(Int32(group))
        next[key] = index
        return index
    }

    func groupSet(_ set: UInt32, outside: Bool) -> GroupSet {
        var groups: [Int] = []
        var current = set
        while current != 0 {
            groups.append(Int(lastGroups[Int(current)]))
            current = parents[Int(current)]
        }
        return GroupSet(groups, outside: outside)
    }
}

/// Files that share blocks: an APFS clone family, or the links of one inode.
struct Family {
    static let unsetBucket: Int32 = -2
    static let mixedBuckets: Int32 = -1

    var sharedBytes: Int64 = 0
    /// The family's groups, as a number in its shard's `GroupSetTable`.
    var groupSet: UInt32 = 0
    /// The one bucket holding every member, or `mixedBuckets`.
    var bucket: Int32 = Family.unsetBucket
    var firstBucket: Int32 = Family.unsetBucket
    var firstGroup: Int32 = 0
    var members: UInt32 = 0
    /// Link count for hard links, full-clone reference count for clones. Zero when unknown.
    /// More expected than found means copies outside the scan hold the blocks.
    var expectedMembers: UInt32 = 0
    /// Set when some member's blocks are also held by clones the family cannot see.
    var sharesBlocksOutside = false
    var firstDevice: Int32 = 0
    var firstInode: UInt64 = 0

    mutating func add(sharedBytes bytes: Int64, group: Int, bucket newBucket: Int, device: Int32, inode: UInt64, sets: GroupSetTable) {
        sharedBytes = max(sharedBytes, bytes)
        groupSet = sets.adding(group, to: groupSet)
        let incoming = Int32(newBucket)
        if bucket == Family.unsetBucket {
            bucket = incoming
            firstBucket = incoming
            firstGroup = Int32(group)
            firstDevice = device
            firstInode = inode
        } else if bucket != incoming {
            bucket = Family.mixedBuckets
        }
        members += 1
    }
}

/// A file object on one volume: the inode for hard links, the clone id for clones.
/// Ids repeat across volumes, so the device is part of the key.
struct FileKey: Hashable {
    var device: Int32
    var id: UInt64
}

/// Families keyed by clone id or inode, split into shards by key.
/// One thread builds each shard, so no locks are needed.
final class FamilyTable: @unchecked Sendable {
    final class Shard {
        var clones: [FileKey: Family] = [:]
        var hardLinks: [FileKey: Family] = [:]
        let groupSets = GroupSetTable()
    }

    static let shardBits: UInt64 = 5
    static let shardCount = 1 << Int(shardBits)

    let shards: [Shard] = (0..<FamilyTable.shardCount).map { _ in Shard() }

    static func shardIndex(for key: UInt64) -> Int {
        Int((key &* 0x9E37_79B9_7F4A_7C15) >> (64 - shardBits))
    }
}

/// Reads APFS facts about one file by inode, through /.vol/<device>/<inode>.
/// Used for the few files whose answer the bulk directory read cannot give or that may have gone stale.
/// One probe per thread: it reuses one request and one buffer.
final class FileProbe {
    // ATTR_CMNEXT_PRIVATESIZE and ATTR_CMNEXT_CLONE_REFCNT, read through forkattr with FSOPT_ATTR_CMN_EXTENDED.
    private static let privateSizeBit: attrgroup_t = 0x0000_0008
    private static let cloneCountBit: attrgroup_t = 0x0000_1000
    // FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW
    private static let options: UInt32 = 0x20 | 0x1
    private static let bufferSize = 32

    private var request = attrlist()
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: FileProbe.bufferSize, alignment: 8)

    init() {
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    }

    deinit {
        buffer.deallocate()
    }

    /// Blocks only this file holds. Nil when APFS does not answer.
    func privateBytes(device: Int32, inode: UInt64) -> Int64? {
        guard read(Self.privateSizeBit, valueLength: 8, device: device, inode: inode) else { return nil }
        return buffer.loadUnaligned(fromByteOffset: 4, as: Int64.self)
    }

    /// Full clones of the file's data for a clone, the link count for a hard link.
    func copies(of entry: SharedEntry, device: Int32) -> UInt16? {
        if entry.isHardLink {
            var info = stat()
            guard lstat("/.vol/\(device)/\(entry.inode)", &info) == 0 else { return nil }
            return UInt16(clamping: info.st_nlink)
        }
        guard read(Self.cloneCountBit, valueLength: 4, device: device, inode: entry.inode) else { return nil }
        return UInt16(clamping: buffer.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
    }

    /// Fills the buffer with one fork attribute: a 4-byte length, then the value.
    private func read(_ attribute: attrgroup_t, valueLength: UInt32, device: Int32, inode: UInt64) -> Bool {
        request.forkattr = attribute
        return getattrlist("/.vol/\(device)/\(inode)", &request, buffer, Self.bufferSize, Self.options) == 0
            && buffer.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == 4 + valueLength
    }
}
