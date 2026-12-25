// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

import Foundation
import SPFKBase

extension OriginalsStore {
    /// Puts a finished render in place of `url`, keeping `url`'s original first when `originals` is set.
    ///
    /// The order is the point: keep, swap, note. A swap that fails discards what this keep made. A
    /// failed note is logged, since the render is already in place. `rendered` is removed whenever
    /// this throws.
    public static func replace(
        _ url: URL,
        with rendered: URL,
        kinds: [String],
        keeping originals: OriginalsStore?
    ) throws {
        var kept: KeptOriginal?

        do {
            kept = try originals?.keep(url)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: rendered)
        } catch {
            if let kept { originals?.discard(kept, unmarking: url) }
            try? FileManager.default.removeItem(at: rendered)
            throw error
        }

        do {
            if let originals {
                try originals.noteRender(of: url, kinds: kinds)
            } else {
                try removeRevertedMarks(from: url)
            }
        } catch {
            Log.error("The render of \(url.lastPathComponent) could not be noted beside its original", error)
        }
    }
}
