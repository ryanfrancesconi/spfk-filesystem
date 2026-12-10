// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import Foundation
    import os
    import SPFKBase
    @testable import SPFKFileSystem
    import SPFKTesting
    import Testing

    /// A stream callback already in flight when `stop()` runs.
    ///
    /// Writes come from another process: the stream ignores this one's own changes.
    @Suite(.serialized, .tags(.file, .slow))
    struct FileModificationObserverStopTests {
        private final class CountingDelegate: FileModificationObserverDelegate {
            private let deliveries = OSAllocatedUnfairLock(initialState: [[URL: FileModificationKind]]())

            var count: Int { deliveries.withLock(\.count) }

            func fileModificationObserver(didDetectModifications modifications: [URL: FileModificationKind]) async {
                deliveries.withLock { $0.append(modifications) }
            }
        }

        private static func makeDirectory(_ name: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("fmo-stop-\(name)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // FSEvents reports `/private/var`, not the `/var` symlink the temporary directory is under.
            return url.path.hasPrefix("/var/") ? URL(fileURLWithPath: "/private" + url.path) : url
        }

        private static func touchExternally(_ url: URL) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
            process.arguments = [url.path]
            try process.run()
            process.waitUntilExit()
        }

        /// A callback taken before `stop()` and handled after it is neither delivered nor cached, so
        /// a later `start()` still reports the change. A large re-index in an already watched
        /// directory holds the actor while the stream's callback captures the observer; `stop()` is
        /// queued ahead of that callback, so no stream exists when it is handled.
        @Test func aCallbackInFlightAtStopIsIgnored() async throws {
            let watched = try Self.makeDirectory("watched")
            let other = try Self.makeDirectory("other")
            defer {
                try? FileManager.default.removeItem(at: watched)
                try? FileManager.default.removeItem(at: other)
            }

            let file = watched.appendingPathComponent("tracked.txt")
            try Data("a".utf8).write(to: file)
            let anchor = other.appendingPathComponent("anchor.txt")
            try Data("a".utf8).write(to: anchor)

            let filler = (0 ..< 300_000).map { other.appendingPathComponent("absent-\($0).txt") }
            let delegate = CountingDelegate()
            var cachedAfterStop = 0

            for _ in 0 ..< 5 {
                let before = FileModificationState(url: file)
                let initial = [file: before, anchor: FileModificationState(url: anchor)]

                // Same two directories, so this re-indexes without restarting the stream.
                var reindexed = initial
                for url in filler {
                    reindexed[url] = before
                }

                let observer = FileModificationObserver(
                    trackedFiles: initial,
                    delegate: delegate,
                    latency: 0.02,
                    coalescingInterval: 0.01
                )
                await observer.start()
                try await Task.sleep(for: .milliseconds(100))

                try Self.touchExternally(file)
                let reindex = Task(priority: .high) { await observer.updateTrackedFiles(reindexed) }
                try await Task.sleep(for: .milliseconds(5))
                let stop = Task(priority: .high) { await observer.stop() }

                await reindex.value
                await stop.value
                try await Task.sleep(for: .milliseconds(500))

                if await observer.trackedState(for: file) != before {
                    cachedAfterStop += 1
                }
            }

            #expect(delegate.count == 0)
            #expect(cachedAfterStop == 0)
        }
    }
#endif
