// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import AppKit
    import Foundation
    import os
    import Testing

    @testable import SPFKFileSystem

    /// A volume's event supersedes only that volume's earlier handler, and `stop()` waits for every handler.
    @Suite(.serialized)
    @MainActor
    struct VolumeObserverEventTaskTests {
        /// Mirrors a product's mount handler: a store-wide pass clears every flagged volume now mounted,
        /// then the change is reported unless the task was cancelled meanwhile. The gated volume's mount
        /// handler waits after its store pass until the test releases it.
        final class Handler: VolumeObserverDelegate {
            struct Finished: Sendable, Equatable {
                let url: URL
                let wasCancelled: Bool
            }

            struct State: Sendable {
                var flagged: Set<URL>
                var mounted: Set<URL> = []
                var started: [URL] = []
                var finished: [Finished] = []
                var reported: Set<URL> = []
                var unmounted: [URL] = []
                var renamed: [(to: URL, from: URL)] = []
                var gate: CheckedContinuation<Void, Never>?
                var gateCancelled = false
            }

            let gated: URL
            let state: OSAllocatedUnfairLock<State>

            init(flagged: Set<URL>, gated: URL) {
                self.gated = gated
                state = OSAllocatedUnfairLock(initialState: State(flagged: flagged))
            }

            func volumeObserver(didMount volumeURL: URL) async {
                let changed = state.withLock { state -> Set<URL> in
                    state.started.append(volumeURL)
                    state.mounted.insert(volumeURL)
                    let changed = state.flagged.intersection(state.mounted)
                    state.flagged.subtract(changed)
                    return changed
                }

                if volumeURL == gated {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { continuation in
                            state.withLock { $0.gate = continuation }
                        }
                    } onCancel: {
                        state.withLock { $0.gateCancelled = true }
                    }
                }

                let cancelled = Task.isCancelled
                state.withLock { state in
                    if !cancelled { state.reported.formUnion(changed) }
                    state.finished.append(Finished(url: volumeURL, wasCancelled: cancelled))
                }
            }

            func volumeObserver(didUnmount volumeURL: URL) async {
                state.withLock { $0.unmounted.append(volumeURL) }
            }

            func volumeObserver(didRename volumeURL: URL, from oldVolumeURL: URL) async {
                state.withLock { $0.renamed.append((to: volumeURL, from: oldVolumeURL)) }
            }

            func release() {
                state.withLock { state in
                    defer { state.gate = nil }
                    return state.gate
                }?.resume()
            }
        }

        private func post(_ name: Notification.Name, of url: URL) {
            NSWorkspace.shared.notificationCenter.post(
                name: name,
                object: nil,
                userInfo: [NSWorkspace.volumeURLUserInfoKey: url]
            )
        }

        private func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition() {
                try #require(ContinuousClock.now < deadline, "timed out")
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        /// Runs `body` against a started observer, stopping it whether or not `body` throws.
        private func withObserver(
            _ handler: Handler,
            _ body: (VolumeObserver) async throws -> Void
        ) async throws {
            let observer = VolumeObserver(delegate: handler)
            observer.start()
            do {
                try await body(observer)
            } catch {
                handler.release()
                await observer.stop()
                throw error
            }
            await observer.stop()
        }

        private func volume(_ name: String) -> URL {
            URL(fileURLWithPath: "/Volumes/SPFKVolumeObserverTest\(name)-\(UUID().uuidString)")
        }

        @Test func aSecondVolumesMountLetsTheFirstVolumesHandlerFinishAndReport() async throws {
            let first = volume("A")
            let second = volume("B")
            let handler = Handler(flagged: [first, second], gated: first)

            try await withObserver(handler) { _ in
                post(NSWorkspace.didMountNotification, of: first)
                try await waitFor { handler.state.withLock { $0.gate != nil } }

                post(NSWorkspace.didMountNotification, of: second)
                try await waitFor { handler.state.withLock { $0.finished.contains { $0.url == second } } }

                handler.release()
                try await waitFor { handler.state.withLock { $0.finished.count == 2 } }
            }

            let state = handler.state.withLock { $0 }
            #expect(state.started == [first, second])
            #expect(state.finished.first { $0.url == first }?.wasCancelled == false)
            #expect(state.reported == [first, second])
        }

        @Test func anUnmountOfTheSameVolumeCancelsItsMountHandler() async throws {
            let first = volume("A")
            let handler = Handler(flagged: [first], gated: first)

            try await withObserver(handler) { _ in
                post(NSWorkspace.didMountNotification, of: first)
                try await waitFor { handler.state.withLock { $0.gate != nil } }

                post(NSWorkspace.didUnmountNotification, of: first)
                try await waitFor { handler.state.withLock { $0.unmounted == [first] && $0.gateCancelled } }

                handler.release()
                try await waitFor { handler.state.withLock { $0.finished.count == 1 } }
            }

            let state = handler.state.withLock { $0 }
            #expect(state.finished == [.init(url: first, wasCancelled: true)])
            #expect(state.reported.isEmpty)
        }

        @Test func stopCancelsAndWaitsForAHandlerInFlight() async throws {
            let first = volume("A")
            let handler = Handler(flagged: [first], gated: first)
            let observer = VolumeObserver(delegate: handler)
            observer.start()

            post(NSWorkspace.didMountNotification, of: first)
            try await waitFor { handler.state.withLock { $0.gate != nil } }

            let stopping = Task { @MainActor in await observer.stop() }
            try await waitFor { handler.state.withLock { $0.gateCancelled } }

            handler.release()
            await stopping.value

            // Read as soon as `stop()` returns: it has waited for the handler.
            let finished = handler.state.withLock { $0.finished }
            #expect(finished == [.init(url: first, wasCancelled: true)])
        }

        // MARK: - Rename

        @Test func aRenameReportsTheNewAndOldMountPaths() async throws {
            let old = volume("Old")
            let new = volume("New")
            let handler = Handler(flagged: [], gated: old)

            try await withObserver(handler) { _ in
                NSWorkspace.shared.notificationCenter.post(
                    name: NSWorkspace.didRenameVolumeNotification,
                    object: nil,
                    userInfo: [NSWorkspace.volumeURLUserInfoKey: new, NSWorkspace.oldVolumeURLUserInfoKey: old]
                )
                try await waitFor { handler.state.withLock { !$0.renamed.isEmpty } }
            }

            let renamed = handler.state.withLock { $0.renamed }
            #expect(renamed.map(\.to) == [new])
            #expect(renamed.map(\.from) == [old])
        }
    }
#endif
