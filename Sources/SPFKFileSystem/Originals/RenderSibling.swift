// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import AppKit
#endif
import Foundation
import os
import SPFKBase

/// A hidden file written beside another, to be swapped in for it: `.<UUID>-<name>`.
///
/// Beside rather than in a temporary folder, so the swap stays on one volume. A leftover is deleted
/// by a later launch, so never give this name to a file that must be kept.
public enum RenderSibling {
    /// A new sibling name for `url`. Nothing is created.
    public static func url(beside url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)-\(url.lastPathComponent)")
    }

    #if os(macOS)
        /// Runs `render` into a sibling of `url` and returns the sibling. A render that throws leaves none.
        ///
        /// `url` is not touched: the render can read it, and ``OriginalsStore/replace(_:with:kinds:keeping:)``
        /// swaps the sibling in. The first render in a folder also removes what a crash in an earlier
        /// launch left there.
        public nonisolated(nonsending) static func render(
            beside url: URL,
            _ render: (URL) async throws -> Void
        ) async throws -> URL {
            removeStaleOnce(in: url.deletingLastPathComponent())
            let sibling = Self.url(beside: url)

            do {
                try await render(sibling)
            } catch {
                try? FileManager.default.removeItem(at: sibling)
                throw error
            }

            return sibling
        }
    #endif
}

// MARK: - Crash leftovers

extension RenderSibling {
    #if os(macOS)
        /// Folders swept since launch. A leftover older than launch cannot appear in one later.
        private static let sweptFolders = OSAllocatedUnfairLock<Set<URL>>(initialState: [])

        /// ``removeStale(in:olderThan:)`` for files older than this process's launch, once per folder per
        /// launch. Without a launch date nothing is removed.
        private static func removeStaleOnce(in folder: URL) {
            guard sweptFolders.withLock({ $0.insert(folder).inserted }) else { return }
            guard let launch = NSRunningApplication.current.launchDate else { return }

            removeStale(in: folder, olderThan: launch)
        }
    #endif

    /// Removes each sibling in `directory` last modified before `date`. Pass the process's launch date,
    /// so nothing this process is writing is touched.
    static func removeStale(in directory: URL, olderThan date: Date) {
        let names: [String]

        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            Log.error("The render leftovers in \(directory.lastPathComponent) could not be listed", error)
            return
        }

        for name in names where isSiblingName(name) {
            let url = directory.appendingPathComponent(name)

            guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified < date
            else { continue }

            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Log.error("A render leftover could not be removed: \(name)", error)
            }
        }
    }

    /// `.` then a UUID's 36 characters, then `-`.
    static func isSiblingName(_ name: String) -> Bool {
        name.range(of: "^\\.[0-9A-F-]{36}-", options: .regularExpression) != nil
    }
}
