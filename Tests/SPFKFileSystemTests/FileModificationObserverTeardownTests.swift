// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import Foundation
    import os
    import SPFKBase
    @testable import SPFKFileSystem
    import SPFKTesting
    import Testing

    /// Tearing a stream down from the actor or from `deinit` while its callback may be running on
    /// main.
    ///
    /// Writes come from another process: the stream ignores this one's own changes.
    @Suite(.serialized, .tags(.file, .slow))
    struct FileModificationObserverTeardownTests {
        private final class CountingDelegate: FileModificationObserverDelegate {
            private let deliveries = OSAllocatedUnfairLock(initialState: [[URL: FileModificationKind]]())

            var count: Int { deliveries.withLock(\.count) }

            func fileModificationObserver(didDetectModifications modifications: [URL: FileModificationKind]) async {
                deliveries.withLock { $0.append(modifications) }
            }
        }

        private static func makeDirectory(_ name: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("fmo-teardown-\(name)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // FSEvents reports `/private/var`, not the `/var` symlink the temporary directory is under.
            return url.path.hasPrefix("/var/") ? URL(fileURLWithPath: "/private" + url.path) : url
        }

        /// Starts a process rewriting `files` in a tight loop until it is terminated. `exited` finishes
        /// when the process does.
        private static func startWriting(_ files: [URL]) throws -> (process: Process, exited: AsyncStream<Void>) {
            let (exited, continuation) = AsyncStream<Void>.makeStream()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            let paths = files.map { "'\($0.path)'" }.joined(separator: " ")
            process.arguments = ["-c", "while :; do touch \(paths); done"]
            process.terminationHandler = { _ in continuation.finish() }
            try process.run()
            return (process, exited)
        }

        /// Terminates `process` and waits up to `timeout` for it to exit, then kills it.
        ///
        /// `waitUntilExit()` has no timeout and spins a run loop on a cooperative thread.
        private static func stop(_ process: Process, exited: AsyncStream<Void>, timeout: Duration = .seconds(5)) async {
            process.terminate()
            let didExit = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await _ in exited {}
                    return !Task.isCancelled
                }
                group.addTask {
                    try? await Task.sleep(for: timeout)
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            if !didExit {
                kill(process.processIdentifier, SIGKILL)
            }
        }

        /// Streams torn down from the actor, and from `deinit`, while events keep arriving on main.
        @Test func stoppingAndReleasingObserversUnderLoadIsSafe() async throws {
            let directory = try Self.makeDirectory("stress")
            defer { try? FileManager.default.removeItem(at: directory) }

            let files = try (0 ..< 4).map { index -> URL in
                let url = directory.appendingPathComponent("tracked-\(index).txt")
                try Data("a".utf8).write(to: url)
                return url
            }

            let (writer, writerExited) = try Self.startWriting(files)
            defer { writer.terminate() }

            let delegate = CountingDelegate()
            weak var last: FileModificationObserver?

            for iteration in 0 ..< 500 {
                do {
                    let observer = FileModificationObserver(
                        trackedFiles: Dictionary(uniqueKeysWithValues: files.map { ($0, FileModificationState(url: $0)) }),
                        delegate: delegate,
                        latency: 0,
                        coalescingInterval: 0.001
                    )
                    await observer.start()
                    try await Task.sleep(for: .milliseconds(Int.random(in: 10 ... 60)))

                    // Even iterations tear down through `stop()`, odd ones through `deinit`.
                    if iteration.isMultiple(of: 2) {
                        await observer.stop()
                    }

                    last = observer
                }
            }

            await Self.stop(writer, exited: writerExited)
            try await Task.sleep(for: .milliseconds(200))

            #expect(last == nil)
            #expect(delegate.count > 0)
        }
    }
#endif
