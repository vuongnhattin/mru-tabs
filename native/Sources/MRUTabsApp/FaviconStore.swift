import AppKit
import Foundation

/// Decodes and caches base64 data-URL favicons as NSImage instances.
public final class FaviconStore {
    private var imagesByDataUrl: [String: NSImage] = [:]
    private var order: [String] = []
    private let maxEntries = 200

    public init() {}

    public func image(forDataUrl dataUrl: String) -> NSImage? {
        if let cached = imagesByDataUrl[dataUrl] {
            return cached
        }
        guard let commaIndex = dataUrl.firstIndex(of: ",") else { return nil }
        let base64Part = String(dataUrl[dataUrl.index(after: commaIndex)...])
        guard let data = Data(base64Encoded: base64Part, options: .ignoreUnknownCharacters),
              let image = NSImage(data: data) else {
            return nil
        }

        if imagesByDataUrl.count >= maxEntries, let oldest = order.first {
            order.removeFirst()
            imagesByDataUrl.removeValue(forKey: oldest)
        }
        imagesByDataUrl[dataUrl] = image
        order.append(dataUrl)
        return image
    }
}
