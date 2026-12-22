// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

import Foundation

/// Which files hold their original's content again. Marked on the file, since copies share a record.
extension OriginalsStore {
    static let revertedSuffix = ".reverted"

    /// The record of `kept` with only the renders since `url` was last reverted, or nil when there are
    /// none and `url` holds its original.
    ///
    /// Without a revert the record comes back even when it notes no render: a render may have been
    /// saved without keeping.
    public func recordToRevert(_ url: URL, to kept: KeptOriginal) throws -> OriginalRecord? {
        var record = try record(of: kept)
        guard let count = revertedCount(of: url) else { return record }

        record.renders = Array(record.renders.dropFirst(count))
        return record.renders.isEmpty ? nil : record
    }

    /// Marks `url` as holding the content of `kept` again.
    public func markReverted(_ url: URL, to kept: KeptOriginal) throws {
        let count = try record(of: kept).renders.count
        try url.setExtendedAttribute(name: revertedAttributeName, value: Data(String(count).utf8))
    }

    private func revertedCount(of url: URL) -> Int? {
        attribute(revertedAttributeName, of: url)
            .flatMap { Int(String(decoding: $0, as: UTF8.self)) }
            .map { max(0, $0) }
    }

    /// Removes every product's reverted mark, after a render no record notes.
    static func removeRevertedMarks(from url: URL) throws {
        try removeMarks(from: url) { $0.hasSuffix(revertedSuffix) }
    }
}
