// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

#if os(macOS)
    import CoreServices
    import Foundation
    import SPFKBase

    /// Delegate protocol for receiving file modification events from ``FileModificationObserver``.
    public protocol FileModificationObserverDelegate: AnyObject, Sendable {
        /// Called when one or more tracked files have been externally modified.
        /// - Parameter modifications: Each changed file URL and what kind of change it was. Handle
        ///   ``FileModificationKind/attributes`` by refreshing only what lives in the file's
        ///   attributes (Finder tags); a full re-read is only warranted for
        ///   ``FileModificationKind/content``.
        ///
        /// Batches arrive one at a time and in order; a later one waits for this call to return.
        /// ``FileModificationObserver/stop()`` cancels the call in flight.
        func fileModificationObserver(didDetectModifications modifications: [URL: FileModificationKind]) async
    }

    /// Monitors a set of known file URLs for external modifications by watching their parent
    /// directories via a single `FSEventStream`.
    ///
    /// ## How It Works
    ///
    /// 1. On initialization, tracked file URLs are grouped by parent directory.
    /// 2. On `start()`, a single `FSEventStream` is created monitoring all parent directories.
    /// 3. When the stream fires, the observer checks modification dates of tracked files in
    ///    the affected directories.
    /// 4. Modified files are coalesced over a configurable interval before delivery.
    ///
    /// ## Feedback Loop Prevention
    ///
    /// Uses `kFSEventStreamCreateFlagIgnoreSelf` to ignore changes made by the current process.
    /// Additionally provides `suppress()`/`unsuppress()` for explicit suppression during
    /// app-initiated save operations, and `suppress(urls:)`/`unsuppress(urls:)` for a write to a few
    /// files that lasts long enough that every other change must still be seen.
    ///
    /// ## Usage
    ///
    /// ```swift
    /// let observer = FileModificationObserver(
    ///     trackedFiles: playlist.trackedFileModificationState,
    ///     delegate: self
    /// )
    /// await observer.start()
    /// // ... events delivered via delegate.fileModificationObserver(didDetectModifications:) ...
    /// await observer.stop()
    /// ```
    ///
    /// Each reported change is classified as content or attributes-only (see
    /// ``FileModificationKind``), so a Finder tag edit doesn't cost the same as a rewritten file.
    public actor FileModificationObserver {
        /// The delegate receiving modification events.
        public weak var delegate: FileModificationObserverDelegate?

        /// The FSEvents coalescing latency in seconds.
        private let latency: CFTimeInterval

        /// Written only on the actor; `nonisolated(unsafe)` so `deinit` can tear it down.
        nonisolated(unsafe) private var stream: FSEventStreamRef?

        /// Maps directory URL → set of tracked file URLs in that directory.
        var directoryIndex: [URL: Set<URL>]

        /// Maps file URL → last known modification dates, kept separate so a change can be
        /// classified rather than merely detected. See ``FileModificationState``.
        var modificationStates: [URL: FileModificationState]

        /// Coalescing state. A file that changes twice before the flush keeps the more severe
        /// classification -- an attribute write following a content write must not downgrade it.
        var pendingModifications: [URL: FileModificationKind] = [:]

        /// Each pending file's state from before its change, which ``stop()`` puts back.
        var pendingBaselines: [URL: FileModificationState] = [:]
        var coalescingTask: Task<Void, Error>?

        /// The delegate call in flight. Only ``stop()`` cancels it.
        var deliveryTask: Task<Void, Never>?
        let coalescingInterval: TimeInterval

        /// Incoming FSEvents are ignored while this is above zero.
        private var suppressionCount: Int = 0

        /// Files whose changes are ignored, each with its count of open suppressions. See
        /// ``suppress(urls:)``.
        var suppressedFiles: [URL: Int] = [:]

        /// Creates a new file modification observer.
        /// - Parameters:
        ///   - trackedFiles: A mapping of file URLs to their last-known modification state. Seed
        ///     this from what was persisted alongside each file rather than from disk, so a change
        ///     made while the app was closed is caught on the first event.
        ///   - delegate: The delegate to receive modification events.
        ///   - latency: The FSEvents stream latency in seconds. Default is 0.3.
        ///   - coalescingInterval: How long to coalesce modifications before delivery. Default is 0.5.
        public init(
            trackedFiles: [URL: FileModificationState],
            delegate: FileModificationObserverDelegate,
            latency: CFTimeInterval = 0.3,
            coalescingInterval: TimeInterval = 0.5
        ) {
            self.delegate = delegate
            self.latency = latency
            self.coalescingInterval = coalescingInterval
            modificationStates = trackedFiles
            directoryIndex = Self.buildDirectoryIndex(from: Set(trackedFiles.keys))
        }

        /// An observer released without ``stop()`` would otherwise leave its stream running.
        deinit {
            if let stream { Self.tearDown(stream) }
        }

        /// Starts observing the parent directories of tracked files for changes.
        ///
        /// Creates an `FSEventStream` monitoring all unique parent directories. Uses
        /// `kFSEventStreamCreateFlagIgnoreSelf` to avoid reacting to changes made by
        /// the current process.
        ///
        /// Idempotent - calling `start()` while already observing is a no-op.
        public func start() {
            guard stream == nil else { return }
            guard directoryIndex.isNotEmpty else { return }

            // Held across the create, which takes the stream's own reference through `retain`.
            let context = Unmanaged.passRetained(CallbackContext(self))
            defer { context.release() }

            var fsContext = FSEventStreamContext(
                version: 0,
                info: context.toOpaque(),
                retain: CallbackContext.retain,
                release: CallbackContext.release,
                copyDescription: nil
            )

            let pathsToWatch = directoryIndex.keys.map { $0.path as CFString } as CFArray

            guard let newStream = FSEventStreamCreate(
                nil,
                Self.fsEventCallback,
                &fsContext,
                pathsToWatch,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency,
                UInt32(
                    kFSEventStreamCreateFlagFileEvents |
                        kFSEventStreamCreateFlagUseCFTypes |
                        kFSEventStreamCreateFlagNoDefer |
                        kFSEventStreamCreateFlagIgnoreSelf
                )
            ) else {
                Log.error("Failed to create FSEventStream for FileModificationObserver")
                return
            }

            stream = newStream

            FSEventStreamSetDispatchQueue(newStream, .main)
            FSEventStreamStart(newStream)

            Log.debug("FileModificationObserver started monitoring \(directoryIndex.count) directories")
        }

        /// Stops observing and releases the `FSEventStream`.
        ///
        /// Drops pending modifications, leaving each to be found again after a ``start()``. Cancels
        /// the delegate call in flight and waits for it to return. Safe to call multiple times.
        public func stop() async {
            if let stream {
                Self.tearDown(stream)
                self.stream = nil
                Log.debug("FileModificationObserver stopped")
            }

            coalescingTask?.cancel()
            coalescingTask = nil
            pendingModifications.removeAll()

            for (url, baseline) in pendingBaselines where modificationStates[url] != nil {
                modificationStates[url] = baseline
            }
            pendingBaselines.removeAll()

            if let deliveryTask {
                deliveryTask.cancel()
                await deliveryTask.value
            }
        }

        /// Suppresses event processing. Call before the app writes to tracked files.
        ///
        /// Nests: each call needs its own ``unsuppress()``.
        public func suppress() {
            suppressionCount += 1
        }

        /// Resumes event processing after suppression.
        ///
        /// Clamped at zero, so an unbalanced call cannot re-arm a region still open.
        public func unsuppress() {
            suppressionCount = max(0, suppressionCount - 1)
        }

        /// Whether events are currently being ignored.
        var isSuppressed: Bool {
            suppressionCount > 0
        }

        /// Whether the stream is running: false once stopped.
        var isObserving: Bool {
            stream != nil
        }

        /// What the next event in `url`'s directory is compared against.
        func trackedState(for url: URL) -> FileModificationState? {
            modificationStates[url]
        }

        /// The files currently being watched.
        public var trackedURLs: Set<URL> {
            Set(modificationStates.keys)
        }

        /// Updates the set of tracked files. Restarts the stream if the set of monitored
        /// directories changes.
        ///
        /// A file already tracked keeps the later of each date: the caller's can predate a change
        /// already reported, and moving back to them reports it again.
        /// - Parameter newFiles: The new mapping of file URLs to modification state.
        public func updateTrackedFiles(_ newFiles: [URL: FileModificationState]) {
            let oldDirs = Set(directoryIndex.keys)

            modificationStates = newFiles.reduce(into: [:]) { states, entry in
                states[entry.key] = modificationStates[entry.key]?.latest(with: entry.value) ?? entry.value
            }

            // A caller already holding a file's current dates has seen its change.
            pendingBaselines = pendingBaselines.filter { url, _ in
                guard let given = newFiles[url], let current = modificationStates[url] else { return false }
                return given.change(to: current) != nil
            }

            directoryIndex = Self.buildDirectoryIndex(from: Set(newFiles.keys))
            let newDirs = Set(directoryIndex.keys)

            if oldDirs != newDirs {
                if let stream {
                    Self.tearDown(stream)
                    self.stream = nil
                }
                start()
            }
        }
    }

    // MARK: - Directory Index

    extension FileModificationObserver {
        /// Groups file URLs by their parent directory.
        static func buildDirectoryIndex(from trackedFiles: Set<URL>) -> [URL: Set<URL>] {
            var index = [URL: Set<URL>]()

            for url in trackedFiles {
                let dir = url.deletingLastPathComponent()
                index[dir, default: []].insert(url)
            }

            return index
        }
    }

    // MARK: - FSEvents Callback

    extension FileModificationObserver {
        /// Stops and releases `stream` from any thread, while a callback may be running on main.
        /// FSEvents drops a delivery for a released stream; `FileModificationObserverTeardownTests`
        /// stresses this under Address and Thread Sanitizer. A callback task already started
        /// holds the observer, and ``handleFSEvents(paths:flags:)`` ignores it once stopped.
        nonisolated static func tearDown(_ stream: FSEventStreamRef) {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }

        /// Context object bridging the C callback to the Swift actor. Owned by the stream.
        private final class CallbackContext: Sendable {
            weak let observer: FileModificationObserver?

            init(_ observer: FileModificationObserver) {
                self.observer = observer
            }

            static let retain: CFAllocatorRetainCallBack = { info in
                guard let info else { return nil }
                _ = Unmanaged<CallbackContext>.fromOpaque(info).retain()
                return info
            }

            static let release: CFAllocatorReleaseCallBack = { info in
                guard let info else { return }
                Unmanaged<CallbackContext>.fromOpaque(info).release()
            }
        }

        /// The C function pointer callback for FSEventStream.
        private static let fsEventCallback: FSEventStreamCallback = {
            _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info else { return }

            let context = Unmanaged<CallbackContext>.fromOpaque(info).takeUnretainedValue()
            guard let observer = context.observer else { return }

            // Extract paths from the CFArray
            guard let pathArray = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else {
                return
            }

            // Extract flags into an array for safe transfer
            let flags = (0 ..< numEvents).map { eventFlags[$0] }

            Task {
                await observer.handleFSEvents(paths: pathArray, flags: flags)
            }
        }
    }

    // MARK: - CustomStringConvertible

    extension FileModificationObserver: CustomStringConvertible {
        public nonisolated var description: String {
            "FileModificationObserver"
        }
    }
#endif
