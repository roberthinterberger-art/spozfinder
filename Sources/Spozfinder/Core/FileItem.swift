import Foundation
import UniformTypeIdentifiers

struct FileItem: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let isSymlink: Bool
    let size: Int64?
    let modified: Date?
    let created: Date?
    let kind: String
    let tags: [String]

    var ext: String { url.pathExtension.lowercased() }
    /// Ordner, in den navigiert wird (Pakete wie .app zählen als Datei)
    var isFolder: Bool { isDirectory && !isPackage }

    // Sortier-Schlüssel (nicht-optional, für Table)
    var sizeSortKey: Int64 { isFolder ? -1 : (size ?? 0) }
    var modifiedSortKey: Date { modified ?? .distantPast }
    var createdSortKey: Date { created ?? .distantPast }

    static let resourceKeys: [URLResourceKey] = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey,
        .fileSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey, .creationDateKey,
        .localizedTypeDescriptionKey, .tagNamesKey,
    ]

    init(url: URL) {
        let v = try? url.resourceValues(forKeys: Set(Self.resourceKeys))
        self.url = url
        self.name = v?.name ?? url.lastPathComponent
        self.isDirectory = v?.isDirectory ?? false
        self.isPackage = v?.isPackage ?? false
        self.isHidden = v?.isHidden ?? url.lastPathComponent.hasPrefix(".")
        self.isSymlink = v?.isSymbolicLink ?? false
        self.size = (v?.fileSize).map(Int64.init)
        self.modified = v?.contentModificationDate
        self.created = v?.creationDate
        self.kind = v?.localizedTypeDescription ?? (isDirectory ? "Ordner" : "Dokument")
        self.tags = v?.tagNames ?? []
    }
}

enum DirectoryLoader {
    static func load(_ url: URL, showHidden: Bool) -> Result<[FileItem], Error> {
        do {
            var opts: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants]
            if !showHidden { opts.insert(.skipsHiddenFiles) }
            let urls = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: FileItem.resourceKeys, options: opts)
            return .success(urls.map(FileItem.init(url:)))
        } catch {
            return .failure(error)
        }
    }
}

/// Beobachtet einen Ordner und meldet Änderungen (für Auto-Refresh)
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?

    init?(url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: .main)
        src.setEventHandler(handler: onChange)
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }
    deinit { source?.cancel() }
}
