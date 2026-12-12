//
//  IconCache.swift
//  Pearcleaner
//

import AppKit

/// Shared downscaled icon cache. NSWorkspace icon lookup is expensive and the
/// full-size images waste memory, so each icon is rendered once at the point
/// size the UI asks for and reused. Callers include background scan workers,
/// so nothing here touches `lockFocus` (main-thread only): the drawing handler
/// initializer is safe off the main thread.
final class IconCache {
    static let shared = IconCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 500
    }

    /// File/folder icon for `path`, drawn at `size` points. Falling back to the
    /// unscaled system icon keeps the old never-nil behaviour for odd paths.
    func icon(forPath path: String, size: CGFloat = 32) -> NSImage {
        let key = "\(path)|\(size)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let source = NSWorkspace.shared.icon(forFile: path)
        let scaled = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            source.draw(in: rect)
            return true
        }
        cache.setObject(scaled, forKey: key)
        return scaled
    }
}
