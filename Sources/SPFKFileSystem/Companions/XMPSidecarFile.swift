// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

import Foundation
import os
import UniformTypeIdentifiers

/// Where a file's XMP sidecar is: `<basename>.xmp` beside it, the name Adobe's apps read and write.
public enum XMPSidecarFile {
    /// Whether `url`'s metadata belongs in a sidecar: a camera RAW other than DNG, by extension.
    public static func isUsed(for url: URL) -> Bool {
        let pathExtension = url.pathExtension
        if let known = usesByExtension.withLock({ $0[pathExtension] }) { return known }

        let uses = UTType(filenameExtension: pathExtension).map {
            $0.conforms(to: .rawImage) && !$0.conforms(to: dngType)
        } ?? false

        usesByExtension.withLock { $0[pathExtension] = uses }
        return uses
    }

    /// The sidecar's URL: an existing sibling named `<basename>.xmp` in any case, else that name in
    /// lower case. Answered whether or not the file uses a sidecar.
    public static func url(for url: URL) -> URL {
        let base = url.deletingPathExtension().lastPathComponent

        return FileCompanions.existingSibling(of: url, named: base, extensions: ["xmp", "XMP"])
            ?? url.deletingLastPathComponent().appendingPathComponent(base).appendingPathExtension("xmp")
    }

    /// The sidecar's URL when `url` uses one and it exists on disk.
    public static func existing(for url: URL) -> URL? {
        guard isUsed(for: url) else { return nil }
        let sidecar = Self.url(for: url)
        return FileManager.default.fileExists(atPath: sidecar.path) ? sidecar : nil
    }

    private static let dngType = UTType("com.adobe.raw-image") ?? .rawImage

    /// ``isUsed(for:)`` by extension: the type lookup costs microseconds, and a selection asks per file.
    private static let usesByExtension = OSAllocatedUnfairLock(initialState: [String: Bool]())
}
