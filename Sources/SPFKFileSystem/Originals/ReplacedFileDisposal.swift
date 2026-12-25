// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

import Foundation

/// A replaced file that could not be disposed of, and where it still is.
public struct ReplacedFileLeftError: Error {
    public let location: URL
    public let underlying: any Error
}

/// What Revert to Original does with the file it replaced.
public enum ReplacedFileDisposal: Sendable {
    /// Moves it to the Trash under the file's own name.
    case trash

    /// Removes it. For tests, which would otherwise fill the user's Trash.
    case delete

    /// Leaves it and throws. For tests.
    case refuse

    /// A hidden name beside `url` to hold the file replaced there until it is disposed of. Never the
    /// render-sibling shape, which a sweep deletes.
    public static func holdingURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".spfk-replaced-\(UUID().uuidString)-\(url.lastPathComponent)")
    }

    /// Disposes of `backup`, the replaced file under a hidden name, as `name`.
    ///
    /// - Returns: where it landed in the Trash, or nil when deleted.
    /// - Throws: ``ReplacedFileLeftError``.
    @discardableResult
    public func dispose(of backup: URL, named name: String) throws -> URL? {
        do {
            switch self {
            case .trash:
                return try trash(backup, named: name)
            case .delete:
                try FileManager.default.removeItem(at: backup)
                return nil
            case .refuse:
                throw CocoaError(.fileWriteNoPermission)
            }
        } catch let error as ReplacedFileLeftError {
            throw error
        } catch {
            throw ReplacedFileLeftError(location: backup, underlying: error)
        }
    }

    private func trash(_ backup: URL, named name: String) throws -> URL? {
        let fileManager = FileManager.default

        // Renamed inside a hidden folder on the same volume, so the folder never shows the real name twice.
        let folder = Self.holdingURL(for: backup.deletingLastPathComponent().appendingPathComponent(name))
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)

        // Only when empty: a file that could be neither trashed nor moved back stays in it.
        defer { rmdir(folder.path) }

        let named = folder.appendingPathComponent(name)
        try fileManager.moveItem(at: backup, to: named)

        do {
            var result: NSURL?
            try fileManager.trashItem(at: named, resultingItemURL: &result)
            return result as URL?
        } catch {
            do {
                try fileManager.moveItem(at: named, to: backup)
            } catch {
                throw ReplacedFileLeftError(location: named, underlying: error)
            }
            throw error
        }
    }
}
