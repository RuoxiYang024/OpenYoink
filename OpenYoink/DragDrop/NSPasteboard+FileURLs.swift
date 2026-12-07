import AppKit

extension NSPasteboard {
    /// File URLs on the pasteboard, in pasteboard order.
    func fileURLs() -> [URL] {
        let modern = (readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? [])
            .compactMap { ($0 as? NSURL).map { $0 as URL } }
        if !modern.isEmpty {
            return modern
        }
        let legacy = (propertyList(forType: PasteboardTypes.legacyFilenames) as? [String]) ?? []
        return legacy.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
    }
}
