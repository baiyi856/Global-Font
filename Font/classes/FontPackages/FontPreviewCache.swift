import CoreText
import Foundation

final class FontPreviewCache {
    private let descriptors = NSCache<NSURL, CTFontDescriptor>()

    init() {
        descriptors.countLimit = 64
    }

    func clear() {
        descriptors.removeAllObjects()
    }

    private nonisolated static func load(_ url: URL, chinese: Bool) -> CTFontDescriptor? {
        guard let faces = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { return nil }
        guard chinese else { return faces.first }
        return faces.first {
            let name = CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String
            return name == ".PingFangUITextSC-Regular" || name == "PingFangSC-Regular"
        } ?? faces.first
    }

    func descriptor(at url: URL, chinese: Bool) async -> CTFontDescriptor? {
        if let cached = descriptors.object(forKey: url as NSURL) { return cached }
        let loaded = await Task.detached(priority: .utility) {
            Self.load(url, chinese: chinese)
        }.value
        guard !Task.isCancelled, let loaded else { return nil }
        descriptors.setObject(loaded, forKey: url as NSURL)
        return loaded
    }

    func font(at url: URL, size: CGFloat, chinese: Bool) async -> CTFont? {
        guard let descriptor = await descriptor(at: url, chinese: chinese) else { return nil }
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}
