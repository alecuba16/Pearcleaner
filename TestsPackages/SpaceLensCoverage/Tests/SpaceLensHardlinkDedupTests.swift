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