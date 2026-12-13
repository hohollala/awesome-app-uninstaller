import Foundation

struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
struct CoreChecks {
    static func main() async {
        do {
            try await run()
        } catch {
            print("FAIL: \(error)")
            exit(1)
        }
    }

    static func run() async throws {
        let posixDenial = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue, userInfo: [NSUnderlyingErrorKey: posixDenial])
        try check(RemovalError.isPermissionError(wrapped), "Permission issues wrapped by Foundation get a Finder recovery action")
        let workspaceDenial = NSError(domain: NSOSStatusErrorDomain, code: -5000)
        try check(RemovalError.isPermissionError(workspaceDenial), "Workspace permission denials get a Finder recovery action")
        try check(!RemovalError.isPermissionError(CocoaError(.fileNoSuchFile)), "A missing item is not reported as a permission issue")
        print("PASS: classifying direct and wrapped filesystem permission errors")

        try await withCatalog { catalog, root, _ in
            var appURL = try makeApp(in: root, name: "LockedFixture-\(UUID().uuidString)")
            let app = try discoveredApp(in: catalog, at: appURL)
            var values = URLResourceValues()
            values.isUserImmutable = true
            try appURL.setResourceValues(values)
            defer {
                values.isUserImmutable = false
                try? appURL.setResourceValues(values)
            }
            let issues = try catalog.removalBlockers(app, runningURLs: [appURL])
            try check(issues.contains(.running) && issues.contains(.userLocked), "Preflight reports simultaneous blockers")
            try await expect(.userLocked) {
                _ = try await catalog.moveToTrash(app, runningURLs: [])
            }
            try check(FileManager.default.fileExists(atPath: appURL.path), "A locked app stays in place")
            try catalog.unlockApp(app)
            let refreshedURL = URL(fileURLWithPath: appURL.path, isDirectory: true)
            let locked = try refreshedURL.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable
            try check(locked == false && FileManager.default.fileExists(atPath: appURL.path), "Explicit unlocking clears the Finder flag without moving the app")
            print("PASS: a locked app reports the specific blocker and can be unlocked on request")
        }

        try await withCatalog { _, root, _ in
            let appURL = try makeApp(in: root, name: "AppManagementFixture")
            let catalog = ApplicationCatalog(roots: [root], ownBundle: nil, recycleApp: { _ in
                throw NSError(domain: NSOSStatusErrorDomain, code: -5000)
            })
            let app = try discoveredApp(in: catalog, at: appURL)
            try await expect(.appManagementCheck(domain: NSOSStatusErrorDomain, code: -5000)) {
                _ = try await catalog.moveToTrash(app, runningURLs: [])
            }
            try check(FileManager.default.fileExists(atPath: appURL.path), "Workspace denial leaves the original app in place")
            print("PASS: an unexplained Workspace permission denial preserves the native error for an App Management check")
        }

        try await withCatalog { catalog, root, _ in
            let editorFolder = root.appendingPathComponent("Unity/Hub/Editor/6000.3", isDirectory: true)
            _ = try makeApp(in: editorFolder, name: "Unity", metadataOverrides: [
                "CFBundleIdentifier": "com.unity3d.UnityEditor5.x", "LSBackgroundOnly": true, "CFBundleIconName": "EditorIcon"
            ])
            _ = try makeApp(in: editorFolder.appendingPathComponent("PlaybackEngines/AndroidPlayer/SDK/tools/lib"), name: "monitor")
            _ = try makeApp(in: root, name: "URL Handler", metadataOverrides: ["LSBackgroundOnly": true])
            _ = try makeApp(in: root, name: "Desktop Client", metadataOverrides: ["LSBackgroundOnly": true, "CFBundleIconFile": "Client.icns"])
            _ = try makeApp(in: root, name: "Status Menu", metadataOverrides: ["LSUIElement": true])
            _ = try makeApp(in: root.appendingPathComponent("Tools/PlaybackEngines"), name: "Standalone")
            let names = try catalog.discover().map(\.name).sorted()
            try check(names == ["Desktop Client", "Standalone", "Status Menu", "Unity"], "Expected user-facing apps and no SDK or background helpers, found \(names)")
            print("PASS: user-facing apps stay visible while Unity SDK and background-only helpers are excluded")
        }

        try await withCatalog { catalog, root, temporary in
            let appURL = try makeApp(in: root.appendingPathComponent("Utilities"), name: "Sample")
            _ = try makeApp(in: appURL.appendingPathComponent("Contents/Helpers"), name: "Helper")
            let elsewhere = try makeApp(in: temporary, name: "Outside")
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Alias.app"), withDestinationURL: elsewhere)
            let components = root.appendingPathComponent("Editor/PlaybackEngines", isDirectory: true)
            _ = try makeApp(in: components, name: "PlayerTemplate", packageType: nil, hasIdentifier: false)
            _ = try makeApp(in: components, name: "LoadableBundle", packageType: "BNDL")
            _ = try makeApp(in: root, name: "Incomplete", hasExecutable: false)
            _ = try makeApp(in: root, name: "Legacy", packageType: nil)

            let apps = try catalog.discover()
            try check(apps.map(\.name).sorted() == ["Legacy", "Sample"], "Expected Legacy and Sample, found \(apps.map(\.name))")
            guard let app = apps.first(where: { $0.name == "Sample" }) else { throw CheckFailure(description: "Sample app missing") }
            try check(app.version == "1.2.3", "Scanning reads the version")
            try check(app.matches("  sample  ") && app.matches("org.example.sample") && !app.matches("xyz"), "Search matches names and bundle IDs")
            try check((catalog.size(of: app) ?? 0) > 0, "Bundle size includes its files")
            try await expect(.running) { _ = try await catalog.moveToTrash(app, runningURLs: [appURL]) }
            try await expect(.protectedLocation) {
                let ownCatalog = ApplicationCatalog(roots: [root], ownBundle: appURL)
                _ = try await ownCatalog.moveToTrash(app, runningURLs: [])
            }
            try await expect(.protectedLocation) {
                let otherCatalog = ApplicationCatalog(roots: [temporary.appendingPathComponent("Other")], ownBundle: nil)
                _ = try await otherCatalog.moveToTrash(app, runningURLs: [])
            }
            let saved = temporary.appendingPathComponent("Original.app")
            try FileManager.default.moveItem(at: appURL, to: saved)
            _ = try makeApp(in: appURL.deletingLastPathComponent(), name: "Sample")
            try await expect(.changed) { _ = try await catalog.moveToTrash(app, runningURLs: []) }
            try FileManager.default.removeItem(at: appURL)
            try FileManager.default.createSymbolicLink(at: appURL, withDestinationURL: elsewhere)
            try await expect(.changed) { _ = try await catalog.moveToTrash(app, runningURLs: []) }
            try check(FileManager.default.fileExists(atPath: elsewhere.path), "The outside app survives a symlink replacement")
            print("PASS: discovery, metadata, search, size, running/self/outside protection, and stale selection")
        }

        try await withCatalog { catalog, root, _ in
            let appURL = try makeApp(in: root, name: "AppCleanerPermissionFixture-\(UUID().uuidString)")
            guard let app = try catalog.discover().first else { throw CheckFailure(description: "Permission fixture missing") }
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
            try await expect(.folderWriteDenied) { _ = try await catalog.moveToTrash(app, runningURLs: []) }
            try check(FileManager.default.fileExists(atPath: appURL.path), "An app stays in place when permissions deny removal")
            print("PASS: real permission denial leaves the isolated app in place")
        }

        try await withCatalog { _, root, temporary in
            let appURL = try makeApp(in: root, name: "AppCleanerFixture-\(UUID().uuidString)")
            let catalog = ApplicationCatalog(
                roots: [root], ownBundle: nil, userLibrary: temporary.appendingPathComponent("Library"),
                recycleApp: { try await ApplicationCatalog.recycleInWorkspace($0) }
            )
            guard let app = try catalog.discover().first else { throw CheckFailure(description: "Trash fixture missing") }
            let cache = try makeRelatedData(in: temporary, directory: "Caches", name: app.bundleID)
            let files = catalog.relatedFiles(for: app, otherInstallations: [])
            let result = try await catalog.moveToTrash(app, runningURLs: [], relatedFiles: files, otherInstallations: [])
            defer { cleanTrash(result) }
            guard let trashedURL = result.appInTrash else {
                throw CheckFailure(description: "Trash did not return a destination")
            }
            try check(!FileManager.default.fileExists(atPath: appURL.path), "The original install path was cleared")
            try check(FileManager.default.fileExists(atPath: trashedURL.appendingPathComponent("Contents/Info.plist").path), "The entire bundle remains in Trash")
            try check(result.failed.isEmpty && result.relatedInTrash.count == 1 && !FileManager.default.fileExists(atPath: cache.path), "Selected data moves after the Workspace app move succeeds")
            try FileManager.default.moveItem(at: trashedURL, to: appURL)
            let restoredApps = try catalog.discover()
            try check(restoredApps.map(\.id) == [app.id], "The restored app is discoverable at its old location")
            print("PASS: Workspace Trash and restore for an isolated app, followed by selected data cleanup")
        }

        try await withCatalog { _, root, temporary in
            let appURL = try makeApp(in: root, name: "Unconfirmed-\(UUID().uuidString)")
            let catalog = ApplicationCatalog(
                roots: [root], ownBundle: nil, userLibrary: temporary.appendingPathComponent("Library"),
                recycleApp: { _ in nil }
            )
            let app = try discoveredApp(in: catalog, at: appURL)
            let cache = try makeRelatedData(in: temporary, directory: "Caches", name: app.bundleID)
            let files = catalog.relatedFiles(for: app, otherInstallations: [])
            try await expect(.trashNotConfirmed) {
                _ = try await catalog.moveToTrash(app, runningURLs: [], relatedFiles: files, otherInstallations: [])
            }
            try check(FileManager.default.fileExists(atPath: appURL.path) && FileManager.default.fileExists(atPath: cache.path), "No related files move without a confirmed app move")
            print("PASS: an unconfirmed app move leaves the app and selected data in place")
        }

        try await withCatalog { catalog, root, temporary in
            let appURL = try makeApp(in: root, name: "FinderDenied-\(UUID().uuidString)")
            let app = try discoveredApp(in: catalog, at: appURL)
            let cache = try makeRelatedData(in: temporary, directory: "Caches", name: app.bundleID)
            let files = catalog.relatedFiles(for: app, otherInstallations: [])
            let deniedFinder: ApplicationCatalog.AppRecycler = { _ in throw RemovalError.finderAutomationDenied }
            try await expect(.finderAutomationDenied) {
                _ = try await catalog.moveToTrash(
                    app, runningURLs: [], relatedFiles: files, otherInstallations: [], recycler: deniedFinder
                )
            }
            try check(FileManager.default.fileExists(atPath: appURL.path) && FileManager.default.fileExists(atPath: cache.path), "An Automation denial leaves the app and selected data intact")

            try FileManager.default.moveItem(at: appURL, to: temporary.appendingPathComponent("Original.app"))
            _ = try makeApp(in: root, name: app.name)
            try await expect(.changed) {
                _ = try await catalog.moveToTrash(app, runningURLs: [], recycler: deniedFinder)
            }
            print("PASS: Finder Automation denial preserves data and stale bundles are rejected before dispatch")
        }

        try await withCatalog { catalog, root, temporary in
            let appURL = try makeApp(in: root, name: "Cleanup-\(UUID().uuidString)")
            let app = try discoveredApp(in: catalog, at: appURL)
            let cache = try makeRelatedData(in: temporary, directory: "Caches", name: app.bundleID)
            let preferences = try makeRelatedData(in: temporary, directory: "Preferences", name: "\(app.bundleID).plist", isDirectory: false)
            let shared = try makeRelatedData(in: temporary, directory: "Caches", name: "\(app.bundleID).shared")
            let support = temporary.appendingPathComponent("Library/Application Support", isDirectory: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: support.appendingPathComponent(app.bundleID), withDestinationURL: shared)
            let related = catalog.relatedFiles(for: app, otherInstallations: [])
            try check(Set(related.map { $0.url.path }) == Set([cache.path, preferences.path]), "Only exact bundle-specific regular files and directories are candidates")
            let otherCopy = try makeApp(in: root.appendingPathComponent("Alternates"), name: app.name)
            try check(catalog.relatedFiles(for: app, otherInstallations: [otherCopy]).isEmpty, "Related files may belong to both app copies")
            try FileManager.default.removeItem(at: otherCopy)

            let selected = related.filter { $0.url.path == cache.path }
            try await expect(.running) {
                _ = try await catalog.moveToTrash(app, runningURLs: [appURL], relatedFiles: selected, otherInstallations: [])
            }
            try check(FileManager.default.fileExists(atPath: cache.path), "An unsuccessful bundle removal preserves selected data")
            let result = try await catalog.moveToTrash(app, runningURLs: [], relatedFiles: selected, otherInstallations: [])
            defer { cleanTrash(result) }
            try check(result.failed.isEmpty && result.relatedInTrash.count == 1, "Only one related file was selected for removal")
            try check(!FileManager.default.fileExists(atPath: cache.path), "The selected cache goes to Trash")
            try check(FileManager.default.fileExists(atPath: preferences.path), "An unchecked preference stays in place")
            try check(FileManager.default.fileExists(atPath: shared.path), "Unrelated data stays in place")
            print("PASS: related file matching, duplicate install protection, and opt-in Trash")
        }

        try await withCatalog { catalog, root, temporary in
            let appURL = try makeApp(in: root, name: "Partial-\(UUID().uuidString)")
            let app = try discoveredApp(in: catalog, at: appURL)
            let cache = try makeRelatedData(in: temporary, directory: "Caches", name: app.bundleID)
            let preferences = try makeRelatedData(in: temporary, directory: "Preferences", name: "\(app.bundleID).plist", isDirectory: false)
            let support = try makeRelatedData(in: temporary, directory: "Application Support", name: app.bundleID)
            let files = catalog.relatedFiles(for: app, otherInstallations: [])
            try check(files.count == 3 && files.allSatisfy { catalog.size(of: $0) == 7 }, "Cache, preferences, and support sizes include their payloads")
            let selected = files.filter { $0.url.path != support.path }
            let parent = cache.deletingLastPathComponent()
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path) }
            let result = try await catalog.moveToTrash(app, runningURLs: [], relatedFiles: selected, otherInstallations: [])
            defer { cleanTrash(result) }
            try check(result.failed.map { $0.url.path } == [cache.path], "A partial failure names the original location")
            try check(result.failed.first?.needsFinder == true, "A related item without write permission offers Finder")
            try check(FileManager.default.fileExists(atPath: cache.path), "An item that failed stays where it was")
            try check(!FileManager.default.fileExists(atPath: preferences.path), "Another selected item can still move")
            try check(FileManager.default.fileExists(atPath: support.path), "Unselected application support stays where it was")
            print("PASS: related file failures preserve inaccessible data and report partial completion")
        }

        try await withCatalog { catalog, root, temporary in
            let appURL = try makeApp(in: root, name: "Changed-\(UUID().uuidString)")
            let app = try discoveredApp(in: catalog, at: appURL)
            let cache = try makeRelatedData(in: temporary, directory: "Caches", name: app.bundleID)
            let files = catalog.relatedFiles(for: app, otherInstallations: [])
            let relocated = temporary.appendingPathComponent("OriginalCache", isDirectory: true)
            try FileManager.default.moveItem(at: cache, to: relocated)
            try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: relocated)
            let result = try await catalog.moveToTrash(app, runningURLs: [], relatedFiles: files, otherInstallations: [])
            defer { cleanTrash(result) }
            try check(result.failed.map { $0.url.path } == [cache.path] && result.relatedInTrash.isEmpty, "A replaced related item is skipped and reported")
            try check(FileManager.default.fileExists(atPath: relocated.path), "A changed symlink points to untouched data")
            print("PASS: replacing a selected file never moves its replacement")
        }

        try await withCatalog { catalog, root, temporary in
            let appURL = try makeApp(in: root, name: "Shared-\(UUID().uuidString)")
            let app = try discoveredApp(in: catalog, at: appURL)
            let cache = try makeRelatedData(in: temporary, directory: "Caches", name: app.bundleID)
            let files = catalog.relatedFiles(for: app, otherInstallations: [])
            let other = try makeApp(in: root.appendingPathComponent("Alternates"), name: app.name)
            let result = try await catalog.moveToTrash(app, runningURLs: [], relatedFiles: files, otherInstallations: [])
            defer { cleanTrash(result) }
            try check(result.failed.map { $0.url.path } == [cache.path], "A newly installed copy sharing the same bundle ID prevents cleanup")
            try check(FileManager.default.fileExists(atPath: other.path) && FileManager.default.fileExists(atPath: cache.path), "Shared data and the second app are preserved")
            print("PASS: shared data is preserved if another copy is installed after review")
        }
    }

    static func withCatalog(_ body: (ApplicationCatalog, URL, URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("AppCleanerChecks-\(UUID().uuidString)", isDirectory: true)
        let root = temporary.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporary) }
        let library = temporary.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: library, withIntermediateDirectories: false)
        try await body(ApplicationCatalog(roots: [root], ownBundle: nil, userLibrary: library), root, temporary)
    }

    static func discoveredApp(in catalog: ApplicationCatalog, at url: URL) throws -> InstalledApp {
        let apps = try catalog.discover()
        guard let app = apps.first(where: { $0.url.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }) else {
            throw CheckFailure(description: "Fixture \(url.lastPathComponent) missing, found \(apps.map { $0.url.lastPathComponent })")
        }
        return app
    }

    static func makeRelatedData(in temporary: URL, directory: String, name: String, isDirectory: Bool = true) throws -> URL {
        let parent = temporary.appendingPathComponent("Library").appendingPathComponent(directory, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let url = parent.appendingPathComponent(name, isDirectory: isDirectory).resolvingSymlinksInPath()
        if isDirectory {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        let payload = isDirectory ? url.appendingPathComponent("payload") : url
        try Data("fixture".utf8).write(to: payload)
        return url
    }

    static func cleanTrash(_ result: RemovalResult) {
        for url in ([result.appInTrash] + result.relatedInTrash).compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func makeApp(
        in directory: URL, name: String, packageType: String? = "APPL",
        hasIdentifier: Bool = true, hasExecutable: Bool = true, metadataOverrides: [String: Any] = [:]
    ) throws -> URL {
        let app = directory.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var metadata: [String: Any] = [
            "CFBundleName": name, "CFBundleExecutable": name, "CFBundleShortVersionString": "1.2.3"
        ]
        metadata["CFBundlePackageType"] = packageType
        if hasIdentifier {
            metadata["CFBundleIdentifier"] = "org.example.\(name.lowercased())"
        }
        metadata.merge(metadataOverrides) { _, override in override }
        let data = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        if hasExecutable {
            let executable = contents.appendingPathComponent("MacOS", isDirectory: true).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: false)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        return app
    }

    static func check(_ ok: Bool, _ message: String) throws {
        guard ok else { throw CheckFailure(description: message) }
    }

    static func expect(_ expected: RemovalError, _ action: () async throws -> Void) async throws {
        do {
            try await action()
            throw CheckFailure(description: "Expected \(expected)")
        } catch let error as RemovalError {
            try check(error == expected, "Expected \(expected), got \(error)")
        }
    }
}
