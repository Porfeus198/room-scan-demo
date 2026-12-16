import Foundation

/// One saved scan: a folder in Documents/Scans holding the model file and any extras.
struct SavedScan: Identifiable, Hashable {
    let folder: URL
    let name: String
    let date: Date
    let modelURL: URL?
    let sizeBytes: Int64
    let photoCount: Int

    var id: URL { folder }

    /// The built-in iOS 3D viewer opens USDZ, not PLY.
    var canPreview: Bool {
        modelURL?.pathExtension.lowercased() == "usdz"
    }
}

final class ScanStore: ObservableObject {
    @Published private(set) var scans: [SavedScan] = []

    static var root: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Scans", isDirectory: true)
    }

    init() {
        reload()
    }

    /// Creates a new folder such as "Room 2026-12-16 21.02.05".
    func makeFolder(kind: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = Self.root.appendingPathComponent("\(kind) \(formatter.string(from: Date()))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let folders = (try? fm.contentsOfDirectory(
            at: Self.root,
            includingPropertiesForKeys: [.creationDateKey, .isDirectoryKey]
        )) ?? []

        var result: [SavedScan] = []
        for folder in folders {
            let values = try? folder.resourceValues(forKeys: [.creationDateKey, .isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let model = files.first { ["usdz", "ply"].contains($0.pathExtension.lowercased()) }
            let photos = ((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent("images").path)) ?? []).filter { $0.lowercased().hasSuffix(".jpg") }.count
            var size = 0
            if let model, let fileSize = try? model.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                size = fileSize
            }
            result.append(SavedScan(
                folder: folder,
                name: folder.lastPathComponent,
                date: values?.creationDate ?? .distantPast,
                modelURL: model,
                sizeBytes: Int64(size),
                photoCount: photos
            ))
        }
        scans = result.sorted { $0.date > $1.date }
    }

    func delete(_ scan: SavedScan) {
        try? FileManager.default.removeItem(at: scan.folder)
        reload()
    }
}
