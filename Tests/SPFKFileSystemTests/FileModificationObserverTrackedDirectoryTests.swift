// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import Foundation
    import os
    import SPFKBase
    @testable import SPFKFileSystem
    import Testing

    /// Files joining the tracked set from a directory the stream was not watching.
    ///
    /// Writes come from another process: the stream ignores this one's own changes.
    @Suite(.serialized, .tags(.file))
    struct FileModificationObserverTrackedDirectoryTests {
        private final class CollectingDelegate: FileModificationObserverDelegate {
            private let delivered = OSAllocatedUnfairLock(initialState: Set<URL>())

            var urls: Set<URL> { delivered.withLock { $0 } }

            func fileModificationObserver(didDetectModifications modifications: [URL: FileModificationKind]) async {
                delivered.withLock { $0.formUnion(modifications.keys) }
            }
        }

        private let root: URL

        init() throws {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("fmo-tracked-directory-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // FSEvents reports `/private/var`, not the `/var` symlink the temporary directory is under.
            root = url.path.hasPrefix("/var/") ? URL(fileURLWithPath: "/private" + url.path) : url
        }

        private func makeFile(in directoryName: String, _ name: String) throws -> URL {
            let directory = root.appendingPathComponent(directoryName)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }

        /// Sets an extended attribute from another process, the way Finder writes a tag.
        private static func setAttribute(on urls: [URL]) throws {
            for url in urls {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                process.arguments = ["-w", "com.spongefork.test", UUID().uuidString, url.path]
                try process.run()
                process.waitUntilExit()
            }
        }

        @Test func aFileAddedFromAnUnwatchedDirectoryIsReported() async throws {
            defer { try? FileManager.default.removeItem(at: root) }

            let watched = try makeFile(in: "a", "watched.txt")
            let added = try makeFile(in: "b", "added.txt")

            let delegate = CollectingDelegate()
            let observer = FileModificationObserver(
                trackedFiles: [watched: FileModificationState(url: watched)],
                delegate: delegate,
                latency: 0.05,
                coalescingInterval: 0.05
            )
            await observer.start()

            await observer.updateTrackedFiles([
                watched: FileModificationState(url: watched),
                added: FileModificationState(url: added),
            ])

            // Long enough that a stream started by the update cannot still be reporting the
            // writes above.
            try await Task.sleep(for: .seconds(1))

            try Self.setAttribute(on: [watched, added])

            let deadline = ContinuousClock.now + .seconds(5)
            while delegate.urls != [watched, added], ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }

            #expect(delegate.urls == [watched, added])

            await observer.stop()
        }
    }
#endif
