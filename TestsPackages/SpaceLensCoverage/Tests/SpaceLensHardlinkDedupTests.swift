//
//  SpaceLensHardlinkDedupTests.swift
//  Pearcleaner
//

import Testing
import Foundation
@testable import SpaceLensCoverage

// walkDirectory reads real files, so each test builds a throwaway tree under
// NSTemporaryDirectory. Allocated size on APFS rounds up to a 4096 block,
// which is why the assertions compare against the walk's own measurement of a
// single-linked reference file instead of a hardcoded byte count.
struct SpaceLensHardlinkDedupTests {

    private func makeTempDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("spacelens-dedup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ bytes: Int, name: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    @Test func hardlinkCountedOnce() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try write(4096, name: "shared.bin", in: dir)
        try FileManager.default.linkItem(at: file, to: dir.appendingPathComponent("alias.bin"))

        let referenceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: referenceDir) }
        try write(4096, name: "single.bin", in: referenceDir)

        let measured = await SpaceLensScanner.walkDirectory(url: referenceDir, skipFirmlinks: false, maxDepth: 1).size
        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.size == measured)
    }

    // Same file hardlinked into two sibling directories: the scan walks each
    // directory as its own subtree, so only a scan-scoped dedup set (not one
    // per walkDirectory call) can count the shared inode once.
    @Test func hardlinkAcrossDirectoriesCountedOncePerScan() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirA = dir.appendingPathComponent("dirA")
        let dirB = dir.appendingPathComponent("dirB")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let file = try write(4096, name: "shared.bin", in: dirA)
        try FileManager.default.linkItem(at: file, to: dirB.appendingPathComponent("shared.bin"))

        let referenceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: referenceDir) }
        try write(4096, name: "single.bin", in: referenceDir)

        // referenceDir is a top-level file-less directory, so both measured trees
        // carry only the one hardlinked file's block-rounded size
        let measured = await SpaceLensScanner.walkDirectory(url: referenceDir, skipFirmlinks: false, maxDepth: 1).size
        let scanner = SpaceLensScanner()
        let scanned = await scanner.scan(target: dir, isFullDisk: false, maxDepth: 1)
        #expect(scanned.size == measured)
    }

    @Test func hardlinkKeepsBothTiles() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try write(4096, name: "shared.bin", in: dir)
        try FileManager.default.linkItem(at: file, to: dir.appendingPathComponent("alias.bin"))

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.children.count == 2)
    }

    @Test func distinctFilesBothCounted() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try write(4096, name: "a.bin", in: dir)
        _ = try write(4096, name: "b.bin", in: dir)

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.children.count == 2)
        #expect(walked.children[0].size == walked.children[1].size)
        #expect(walked.size == walked.children[0].size * 2)
    }

    @Test func unreadableSubfolderMarkedDenied() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let deniedDir = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedDir.path)
        }

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        let child = try #require(walked.children.first { $0.name == "locked" })
        #expect(child.accessError != nil)
        #expect(walked.hasAccessErrors())
    }

    @Test func nestedDeniedFolderDoesNotBlockAncestor() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // The locked folder sits one level down: marking the readable, fully
        // measured "outer" ancestor would block its drilldown, so the walk must
        // leave it untouched and only skip the denied subtree.
        let deniedDir = dir.appendingPathComponent("outer/locked")
        try FileManager.default.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedDir.path)
        }

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        let outer = try #require(walked.children.first { $0.name == "outer" })
        #expect(outer.accessError == nil)
        #expect(!walked.hasAccessErrors())
    }

    @Test func symlinkContributesNothing() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let outsideDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        let target = try write(4096, name: "outside.bin", in: outsideDir)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link.bin"),
                                                   withDestinationURL: target)

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.size == 0)
        #expect(walked.children.isEmpty)
    }
}
// Tooltip second line lives on the model so both charts and the harness share
// one implementation. Nodes are constructed directly: these paths depend only
// on stored state, not on the filesystem.

@Suite struct SpaceLensTooltipDetailTests {
    private func node(size: Int64, isProtected: Bool = false,
                      accessError: String? = nil) -> SpaceLensNode {
        SpaceLensNode(url: URL(fileURLWithPath: "/tmp/peartile"),
                      size: size, isProtected: isProtected, accessError: accessError)
    }

    @Test func accessErrorBeatsEverything() {
        #expect(node(size: 100, isProtected: true, accessError: "Access denied")
            .tooltipDetail() == "Access denied")
    }

    @Test func plainSizeFormatsBytes() {
        #expect(node(size: 4096).tooltipDetail() == formatBytes(4096))
    }

    @Test func protectedZeroSizeDropsTheNumber() {
        #expect(node(size: 0, isProtected: true)
            .tooltipDetail() == String(localized: "System protected"))
    }

    @Test func protectedSizedKeepsNumberAndFlag() {
        let detail = node(size: 4096, isProtected: true).tooltipDetail()
        #expect(detail == formatBytes(4096) + " \u{00b7} " + String(localized: "System protected"))
    }
}

@Suite struct ByteFormatTests {
    // The formatter is locale aware, so pin behavior instead of exact strings:
    // zero renders words, a KB value renders without unit for a plain number.
    @Test func formatBytesMatchesByteCountFormatter() {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        #expect(formatBytes(0) == formatter.string(fromByteCount: 0))
        #expect(formatBytes(1024) == formatter.string(fromByteCount: 1024))
        #expect(formatBytes(5_000_000_000) == formatter.string(fromByteCount: 5_000_000_000))
    }
}
