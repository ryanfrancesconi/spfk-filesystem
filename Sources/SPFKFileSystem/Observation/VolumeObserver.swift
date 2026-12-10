// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import AppKit
    import Foundation
    import SPFKBase

    public protocol VolumeObserverDelegate: AnyObject, Sendable {
        func volumeObserver(didMount volumeURL: URL) async
        func volumeObserver(didUnmount volumeURL: URL) async

        /// A volume renamed in place: still mounted, now at `volumeURL` rather than `oldVolumeURL`.
        func volumeObserver(didRename volumeURL: URL, from oldVolumeURL: URL) async
    }

    /// Observes volume mount, unmount and rename events via NSWorkspace notifications.
    ///
    /// Each volume's handler runs in a task of its own: a later event for the same volume cancels
    /// it, and an event for another volume leaves it to finish.
    ///
    /// ## Usage
    /// ```swift
    /// let observer = VolumeObserver(delegate: self)
    /// observer.start()
    /// // ... events delivered via delegate methods ...
    /// await observer.stop()
    /// ```
    @MainActor
    public final class VolumeObserver {
        public weak var delegate: VolumeObserverDelegate?

        private var mountToken: NSObjectProtocol?
        private var unmountToken: NSObjectProtocol?
        private var renameToken: NSObjectProtocol?

        /// The `UUID` tells a finishing task whether a later event for its volume has replaced it.
        private var eventTasks: [URL: (id: UUID, task: Task<Void, Never>)] = [:]

        public init(delegate: VolumeObserverDelegate) {
            self.delegate = delegate
        }

        /// Begins observing volume mount, unmount and rename events. Idempotent.
        public func start() {
            guard mountToken == nil else { return }

            let nc = NSWorkspace.shared.notificationCenter

            mountToken = nc.addObserver(
                forName: NSWorkspace.didMountNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                Task { @MainActor [weak self] in
                    self?.schedule(volumeURL, priority: .utility) { delegate in
                        await delegate.volumeObserver(didMount: volumeURL)
                    }
                }
            }

            unmountToken = nc.addObserver(
                forName: NSWorkspace.didUnmountNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                Task { @MainActor [weak self] in
                    self?.schedule(volumeURL, priority: .background) { delegate in
                        await delegate.volumeObserver(didUnmount: volumeURL)
                    }
                }
            }

            // Keyed by the new mount path: a later event for the volume arrives under that one.
            renameToken = nc.addObserver(
                forName: NSWorkspace.didRenameVolumeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
                      let oldVolumeURL = notification.userInfo?[NSWorkspace.oldVolumeURLUserInfoKey] as? URL
                else { return }
                Task { @MainActor [weak self] in
                    self?.schedule(volumeURL, priority: .utility) { delegate in
                        await delegate.volumeObserver(didRename: volumeURL, from: oldVolumeURL)
                    }
                }
            }

            Log.debug("VolumeObserver started")
        }

        /// Stops observing, then cancels every in-flight event task and waits for each to return.
        /// Safe to call multiple times.
        public func stop() async {
            let nc = NSWorkspace.shared.notificationCenter
            if let token = mountToken { nc.removeObserver(token) }
            if let token = unmountToken { nc.removeObserver(token) }
            if let token = renameToken { nc.removeObserver(token) }
            mountToken = nil
            unmountToken = nil
            renameToken = nil

            let tasks = eventTasks.values.map(\.task)
            eventTasks.removeAll()
            for task in tasks { task.cancel() }
            for task in tasks { await task.value }

            Log.debug("VolumeObserver stopped")
        }

        private func schedule(
            _ volumeURL: URL,
            priority: TaskPriority,
            _ event: @escaping @Sendable (VolumeObserverDelegate) async -> Void
        ) {
            // A notification already hopping to the main actor when `stop()` ran.
            guard mountToken != nil else { return }

            eventTasks[volumeURL]?.task.cancel()

            let id = UUID()
            let task = Task(priority: priority) { [weak self] in
                if let delegate = self?.delegate {
                    await event(delegate)
                }
                self?.eventTaskDidFinish(volumeURL, id: id)
            }
            eventTasks[volumeURL] = (id, task)
        }

        private func eventTaskDidFinish(_ volumeURL: URL, id: UUID) {
            guard eventTasks[volumeURL]?.id == id else { return }
            eventTasks[volumeURL] = nil
        }
    }
#endif
