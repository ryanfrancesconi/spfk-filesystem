// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import Foundation
    import os
    import SPFKBase
    @testable import SPFKFileSystem
    import Testing

    /// How batches reach the delegate while an earlier one is still being answered, and what a
    /// re-seed does to a state the observer has already moved past.
    ///
    /// Events are fed to `handleFSEvents` directly: the stream ignores this process's own writes.
    @Suite(.serialized, .tags(.file))
    struct FileModificationObserverDeliveryTests {
        /// Holds the first delivery until released or cancelled.
        private final class HoldingDelegate: FileModificationObserverDelegate {
            struct State {
                var started = [Set<URL>]()
                var finished = [Set<URL>]()
                var cancelledAtFinish = [Bool]()
                var held: CheckedContinuation<Void, Never>?
                var released = false
            }

            let state = OSAllocatedUnfairLock(initialState: State())

            func fileModificationObserver(didDetectModifications modifications: [URL: FileModificationKind]) async {
                let urls = Set(modifications.keys)
                let isFirst = state.withLock { state in
                    state.started.append(urls)
                    return state.started.count == 1
                }

                if isFirst {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { continuation in
                            let resumeNow = state.withLock { state in
                                if state.released { return true }
                                state.held = continuation
                                return false
                            }
                            if resumeNow { continuation.resume() }
                        }
                    } onCancel: {
                        release()
                    }
                }

                state.withLock { state in
                    state.finished.append(urls)
                    state.cancelledAtFinish.append(Task.isCancelled)
                }
            }

            func release() {
                let held = state.withLock { state in
                    state.released = true
                    defer { state.held = nil }
                    return state.held
                }
                held?.resume()
            }
        }

        private let root: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("fmo-delivery-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        /// A file in a directory of its own, so an event for it reports nothing else.
        private func makeFile(_ name: String) throws -> URL {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = URL(fileURLWithPath: directory.appendingPathComponent("\(name).txt").path)
            try Data(name.utf8).write(to: url)
            return url
        }

        private static let stale = FileModificationState(contentModificationDate: .distantPast, attributeModificationDate: .distantPast)

        private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + timeout

            while !condition() {
                guard ContinuousClock.now < deadline else {
                    Issue.record("Timed out waiting")
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        @Test func aDeliveryInFlightIsNotCancelledByTheNextBatch() async throws {
            defer { try? FileManager.default.removeItem(at: root) }

            let a = try makeFile("a")
            let b = try makeFile("b")
            let delegate = HoldingDelegate()
            let observer = FileModificationObserver(
                trackedFiles: [a: Self.stale, b: Self.stale], delegate: delegate, coalescingInterval: 0.05
            )
            await observer.start()

            await observer.handleFSEvents(paths: [a.path], flags: [0])
            try await waitUntil { delegate.state.withLock(\.started.count) == 1 }

            await observer.handleFSEvents(paths: [b.path], flags: [0])
            try await Task.sleep(for: .milliseconds(300))

            #expect(delegate.state.withLock(\.started) == [[a]])

            delegate.release()
            try await waitUntil { delegate.state.withLock(\.finished.count) == 2 }

            #expect(delegate.state.withLock(\.finished) == [[a], [b]])
            #expect(delegate.state.withLock(\.cancelledAtFinish) == [false, false])

            await observer.stop()
        }

        @Test func stopCancelsTheDeliveryAndWaitsForIt() async throws {
            defer { try? FileManager.default.removeItem(at: root) }

            let a = try makeFile("a")
            let delegate = HoldingDelegate()
            let observer = FileModificationObserver(trackedFiles: [a: Self.stale], delegate: delegate, coalescingInterval: 0.05)
            await observer.start()

            await observer.handleFSEvents(paths: [a.path], flags: [0])
            try await waitUntil { delegate.state.withLock(\.started.count) == 1 }

            await observer.stop()

            #expect(delegate.state.withLock(\.cancelledAtFinish) == [true])
        }

        /// A change still waiting to be delivered when observation stops is reported after a restart.
        @Test func aChangeDroppedByStopIsReportedAfterARestart() async throws {
            defer { try? FileManager.default.removeItem(at: root) }

            let a = try makeFile("a")
            let delegate = HoldingDelegate()
            delegate.release()
            let observer = FileModificationObserver(trackedFiles: [a: Self.stale], delegate: delegate, coalescingInterval: 0.3)
            await observer.start()
            await observer.handleFSEvents(paths: [a.path], flags: [0])
            await observer.stop()
            #expect(delegate.state.withLock(\.started).isEmpty)

            await observer.start()
            await observer.handleFSEvents(paths: [a.path], flags: [0])
            try await waitUntil { delegate.state.withLock(\.finished.count) == 1 }

            #expect(delegate.state.withLock(\.finished) == [[a]])
            await observer.stop()
        }

        /// The app's own write, taken as the baseline while an earlier change was still waiting.
        @Test func stopKeepsABaselineRefreshedWhileAChangeWaited() async throws {
            defer { try? FileManager.default.removeItem(at: root) }

            let a = try makeFile("a")
            let observer = FileModificationObserver(trackedFiles: [a: Self.stale], delegate: HoldingDelegate())
            await observer.start()
            await observer.handleFSEvents(paths: [a.path], flags: [0])
            await observer.refreshTrackedState(for: [a])

            await observer.stop()

            #expect(await observer.trackedState(for: a) == FileModificationState(url: a))
        }

        /// The table still holds the dates from before a change the observer has already reported.
        @Test func reseedingKeepsAStateTheObserverHasMovedPast() async throws {
            defer { try? FileManager.default.removeItem(at: root) }

            let a = try makeFile("a")
            let observer = FileModificationObserver(trackedFiles: [a: Self.stale], delegate: HoldingDelegate())

            _ = await observer.modifications(in: [a.deletingLastPathComponent()])
            let seen = FileModificationState(url: a)

            await observer.updateTrackedFiles([a: Self.stale])

            #expect(await observer.trackedState(for: a) == seen)
        }

        /// The app's own write, which the observer never saw.
        @Test func reseedingTakesANewerStateFromTheTable() async throws {
            defer { try? FileManager.default.removeItem(at: root) }

            let a = try makeFile("a")
            let observer = FileModificationObserver(trackedFiles: [a: FileModificationState(url: a)], delegate: HoldingDelegate())
            let written = FileModificationState(contentModificationDate: .distantFuture, attributeModificationDate: .distantFuture)

            await observer.updateTrackedFiles([a: written])

            #expect(await observer.trackedState(for: a) == written)
        }
    }
#endif
