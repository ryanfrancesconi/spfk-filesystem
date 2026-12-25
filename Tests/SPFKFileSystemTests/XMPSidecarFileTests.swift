import Foundation
import SPFKBaseTesting
import SPFKFileSystem
import SPFKTesting
import Testing

@Suite(.tags(.file, .xmpSidecar))
final class XMPSidecarFileTests: BinTestCase {
    @Test(arguments: ["raf", "RAF", "cr3", "nef", "arw"])
    func cameraRAWUsesASidecar(pathExtension: String) {
        #expect(XMPSidecarFile.isUsed(for: URL(fileURLWithPath: "/x/DSCF3303.\(pathExtension)")))
    }

    @Test(arguments: ["dng", "DNG", "jpg", "mp4", "xmp", ""])
    func otherFilesDoNot(pathExtension: String) {
        #expect(!XMPSidecarFile.isUsed(for: URL(fileURLWithPath: "/x/DSCF3303.\(pathExtension)")))
    }

    /// Answers are remembered per extension, so interleaved asks keep each its own.
    @Test func interleavedExtensionsKeepTheirOwnAnswers() {
        let names = ["a.nef", "b.dng", "c.NEF", "d.jpg", "e.nef", "f.DNG", "g"]
        let expected = [true, false, true, false, true, false, false]

        for _ in 0 ..< 2 {
            #expect(names.map { XMPSidecarFile.isUsed(for: URL(fileURLWithPath: "/x/\($0)")) } == expected)
        }
    }

    @Test func absentSidecarIsNamedInLowerCase() {
        let raw = bin.appendingPathComponent("DSCF3303.RAF")
        #expect(XMPSidecarFile.url(for: raw) == bin.appendingPathComponent("DSCF3303.xmp"))
        #expect(XMPSidecarFile.existing(for: raw) == nil)
    }

    @Test func existingUpperCaseSidecarIsFound() throws {
        let raw = bin.appendingPathComponent("DSCF3303.RAF")
        let sidecar = bin.appendingPathComponent("DSCF3303.XMP")
        try Data().write(to: raw)
        try Data().write(to: sidecar)

        #expect(XMPSidecarFile.url(for: raw).lastPathComponent == "DSCF3303.XMP")
        #expect(XMPSidecarFile.existing(for: raw)?.lastPathComponent == "DSCF3303.XMP")
    }

    @Test func aDNGNeverReportsAnExistingSidecar() throws {
        let dng = bin.appendingPathComponent("DSCF0060.dng")
        try Data().write(to: bin.appendingPathComponent("DSCF0060.xmp"))
        #expect(XMPSidecarFile.existing(for: dng) == nil)
    }

    @Test func dottedBaseNameKeepsItsDots() {
        let raw = bin.appendingPathComponent("trip.day1.RAF")
        #expect(XMPSidecarFile.url(for: raw).lastPathComponent == "trip.day1.xmp")
    }
}
