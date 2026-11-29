import Foundation

/// Photos → Share → Clip Studio: the share extension copies the files here (in the shared App Group),
/// and the app picks them up on the Clips tab.
enum ShareInbox {
    static let appGroup = "group.com.chasemorrin.clipstudio"

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("ShareInbox", isDirectory: true)
    }

    /// Clears anything left from an earlier share that was never opened, and makes the folder.
    static func reset() {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static var hasItems: Bool {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return files.contains { !$0.hasPrefix(".") }
    }

    /// Moves the shared files into the app's temporary folder, in the order they were shared.
    static func take() -> [URL] {
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        let tmp = FileManager.default.temporaryDirectory
        return files
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { file in
                let dest = tmp.appendingPathComponent("shared-\(UUID().uuidString).\(file.pathExtension)")
                do {
                    try FileManager.default.moveItem(at: file, to: dest)
                    return dest
                } catch {
                    return nil
                }
            }
    }
}
