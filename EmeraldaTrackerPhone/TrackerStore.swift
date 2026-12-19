import Foundation
import UniformTypeIdentifiers

enum TrackerStore {
    static let folderName = "PokemonTracker"
    static let libraryFileName = "library.json"
    private static let bookmarkKey = "PokemonTracker.pickedFolderBookmark"
    private static let fileNameKey = "PokemonTracker.pickedLibraryName"
    private static let declinedKey = "PokemonTracker.declinedICloudLink"
    private static let synced = ["library.json", "photo-examples.json", "photo-examples.f16", "card-webhook.json"]

    private static var accessed: URL?

    static var usesPickedLocation: Bool {
        UserDefaults.standard.data(forKey: bookmarkKey) != nil
    }

    static var shouldOfferICloudLink: Bool {
        !usesPickedLocation && !UserDefaults.standard.bool(forKey: declinedKey)
    }

    static func declineICloudLink() {
        UserDefaults.standard.set(true, forKey: declinedKey)
    }

    static var pickedDescription: String {
        if usesPickedLocation {
            return libraryURL().path
        }
        return localDirectory().appendingPathComponent("library.json").path
    }

    static func dataDirectory() -> URL {
        let fileManager = FileManager.default
        if let override = ProcessInfo.processInfo.environment["POKEMON_TRACKER_LIBRARY"], !override.isEmpty {
            let directory = URL(fileURLWithPath: override).deletingLastPathComponent()
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        }
        if let picked = resolvedPickedFolder() {
            return picked
        }
        if let icloud = iCloudDirectory() {
            migrate(from: localDirectory(), to: icloud)
            return icloud
        }
        return localDirectory()
    }

    static func localDirectory() -> URL {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let directory = base.appendingPathComponent(folderName, isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func botInboxDirectory() -> URL {
        let directory = dataDirectory().appendingPathComponent("bot-inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.startDownloadingUbiquitousItem(at: directory)
        return directory
    }

    static func libraryURL() -> URL {
        let name = UserDefaults.standard.string(forKey: fileNameKey).flatMap { $0.isEmpty ? nil : $0 } ?? "library.json"
        return dataDirectory().appendingPathComponent(name)
    }

    static func iCloudDirectory() -> URL? {
        let fileManager = FileManager.default
        guard let drive = fileManager.url(forUbiquityContainerIdentifier: nil) else {
            return nil
        }
        let directory = drive.appendingPathComponent(folderName, isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return directory
    }

    @discardableResult
    static func adoptPickedURL(_ url: URL) throws -> URL {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let resolved = try resolveSharedFolder(from: url)
        let folder = resolved.folder
        let fileName = resolved.fileName

        let folderAccess = folder.startAccessingSecurityScopedResource()
        defer {
            if folderAccess { folder.stopAccessingSecurityScopedResource() }
        }

        let bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        UserDefaults.standard.set(fileName, forKey: fileNameKey)
        UserDefaults.standard.set(false, forKey: declinedKey)
        accessed = nil
        let library = folder.appendingPathComponent(fileName)
        try? FileManager.default.startDownloadingUbiquitousItem(at: library)
        for name in synced {
            let file = folder.appendingPathComponent(name)
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        }
        _ = resolvedPickedFolder()
        return library
    }

    static func clearPickedLocation() {
        if let accessed {
            accessed.stopAccessingSecurityScopedResource()
        }
        accessed = nil
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: fileNameKey)
        UserDefaults.standard.set(true, forKey: declinedKey)
    }

    enum AdoptError: LocalizedError {
        case notLibrary
        case stale

        var errorDescription: String? {
            switch self {
            case .notLibrary:
                return "Pick iCloud Drive → PokemonTracker, or library.json inside that folder. That is the same folder the Mac app uses."
            case .stale:
                return "That iCloud file could not be opened. Choose it again from Files."
            }
        }
    }

    private static func resolveSharedFolder(from url: URL) throws -> (folder: URL, fileName: String) {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)

        func hasLibrary(_ folder: URL) -> Bool {
            fileManager.fileExists(atPath: folder.appendingPathComponent(libraryFileName).path)
        }

        if isDirectory.boolValue {
            if hasLibrary(url) || url.lastPathComponent == folderName {
                return (url, libraryFileName)
            }
            let nested = url.appendingPathComponent(folderName, isDirectory: true)
            if hasLibrary(nested) || fileManager.fileExists(atPath: nested.path) {
                return (nested, libraryFileName)
            }
            throw AdoptError.notLibrary
        }

        guard url.pathExtension.lowercased() == "json" else {
            throw AdoptError.notLibrary
        }
        let folder = url.deletingLastPathComponent()
        if hasLibrary(folder) {
            return (folder, libraryFileName)
        }
        return (folder, url.lastPathComponent)
    }

    private static func resolvedPickedFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            if stale {
                if let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    UserDefaults.standard.set(fresh, forKey: bookmarkKey)
                }
            }
            if accessed != url {
                accessed?.stopAccessingSecurityScopedResource()
                _ = url.startAccessingSecurityScopedResource()
                accessed = url
            }
            let library = url.appendingPathComponent(UserDefaults.standard.string(forKey: fileNameKey) ?? "library.json")
            try? FileManager.default.startDownloadingUbiquitousItem(at: library)
            return url
        } catch {
            return nil
        }
    }

    private static func migrate(from source: URL, to destination: URL) {
        let fileManager = FileManager.default
        for name in synced {
            let to = destination.appendingPathComponent(name)
            let from = source.appendingPathComponent(name)
            guard !fileManager.fileExists(atPath: to.path), fileManager.fileExists(atPath: from.path) else { continue }
            try? fileManager.copyItem(at: from, to: to)
        }
        for name in synced {
            let file = destination.appendingPathComponent(name)
            guard fileManager.fileExists(atPath: file.path) else { continue }
            try? fileManager.startDownloadingUbiquitousItem(at: file)
        }
    }
}
