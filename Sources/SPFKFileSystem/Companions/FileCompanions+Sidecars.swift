// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

import Foundation
import SPFKBase
import UniformTypeIdentifiers

/// The companions a file's name says it has: a camera RAW's XMP sidecar, and a photo's or movie's
/// `.aae` edit record.
extension FileCompanions {
    /// `url`'s sidecar and edit records that exist on disk. Empty without touching disk for any file
    /// that has none by type.
    ///
    /// A Live Photo's movie is not among them: finding it reads both files, as ``resolve(_:identifiers:)`` does.
    public static func existingSidecars(for url: URL) -> [URL] {
        var companions: [URL] = []

        if let sidecar = XMPSidecarFile.existing(for: url) {
            companions.append(sidecar)
        }

        guard mayHaveEditRecord(url) else { return companions }

        for base in editRecordBaseNames(for: url) {
            guard let record = existingSibling(of: url, named: base, extensions: ["aae", "AAE"]),
                  !companions.contains(record)
            else { continue }

            companions.append(record)
        }

        return companions
    }

    /// Where each of `companions` goes when their owner becomes `owner`, in order: the owner's base
    /// name with the companion's own extension. An original's edit record takes `<base>_O` when the
    /// owner's own record already takes `<base>`, so `IMG_1234.aae` and `IMG_O1234.aae` become
    /// `Trip.aae` and `Trip_O.aae`.
    public static func destinations(for companions: [URL], owner: URL) -> [URL] {
        let folder = owner.deletingLastPathComponent()
        let base = owner.deletingPathExtension().lastPathComponent
        let plain = companions.map { folder.appendingPathComponent(base).appendingPathExtension($0.pathExtension) }
        let names = plain.map { $0.lastPathComponent.lowercased() }

        return companions.indices.map { index in
            guard isOriginalEditRecord(companions[index]),
                  names.indices.contains(where: { $0 != index && names[$0] == names[index] })
            else { return plain[index] }

            return folder.appendingPathComponent(base + "_O").appendingPathExtension(companions[index].pathExtension)
        }
    }

    /// A sibling of `url` named `<base>.<extension>` in any of `extensions`, named as it is on disk.
    static func existingSibling(of url: URL, named base: String, extensions: [String]) -> URL? {
        let folder = url.deletingLastPathComponent()

        for pathExtension in extensions {
            let candidate = folder.appendingPathComponent(base).appendingPathExtension(pathExtension)
            guard FileManager.default.fileExists(atPath: candidate.path) else { continue }

            // A case-insensitive volume finds either spelling; the name on disk is the one to use.
            guard let name = try? candidate.resourceValues(forKeys: [.nameKey]).name else { return candidate }
            return folder.appendingPathComponent(name)
        }

        return nil
    }

    // MARK: - Edit records

    /// `IMG_Onnnn.aae`: Photos' record of the original's edits.
    private static func isOriginalEditRecord(_ url: URL) -> Bool {
        let base = url.deletingPathExtension().lastPathComponent
        let prefix = "IMG_O"
        guard url.pathExtension.lowercased() == "aae", base.hasPrefix(prefix) else { return false }

        return isPhotoNumber(base.dropFirst(prefix.count))
    }

    /// Photos writes an `.aae` beside an edited image or movie it exports.
    private static func mayHaveEditRecord(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie)
    }

    /// The file's own base name, and for `IMG_nnnn` also `IMG_Onnnn`, the record of the original
    /// Photos keeps beside an edited export. `IMG_Ennnn` is a file of its own and takes neither.
    private static func editRecordBaseNames(for url: URL) -> [String] {
        let base = url.deletingPathExtension().lastPathComponent
        let prefix = "IMG_"
        guard base.hasPrefix(prefix) else { return [base] }

        let number = base.dropFirst(prefix.count)
        return isPhotoNumber(number) ? [base, "IMG_O" + number] : [base]
    }

    private static func isPhotoNumber(_ text: Substring) -> Bool {
        text.isNotEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
