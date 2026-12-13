import AppKit
import CoreServices
import Darwin
import Foundation

struct InstalledApp: Identifiable, Sendable {
    let url: URL
    let name: String
    let version: String
    let bundleID: String
    fileprivate let identity: BundleIdentity

    var id: URL { url }

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || name.localizedStandardContains(text) ||
            bundleID.localizedStandardContains(text) ||
            url.deletingPathExtension().lastPathComponent.localizedStandardContains(text)
    }
}

enum RemovalError: LocalizedError, Equatable {
    case protectedLocation, running, changed, permissionDenied, trashNotConfirmed
    case userLocked, systemLocked, readOnlyVolume, folderWriteDenied
    case appManagementCheck(domain: String, code: Int)
    case finderAutomationDenied, finderMoveCancelled, finderMoveFailed(code: Int?)

    var errorDescription: String? {
        switch self {
        case .protectedLocation:
            return "이 앱은 제거할 수 있는 설치 위치에 없거나 현재 사용 중인 앱 정리 도구입니다."
        case .running:
            return "앱이 실행 중입니다. 종료한 뒤 휴지통으로 다시 이동하세요."
        case .changed:
            return "앱을 선택한 뒤 설치 위치나 파일이 바뀌었습니다. 목록을 새로고침한 뒤 다시 선택하세요."
        case .permissionDenied:
            return "이 항목을 휴지통으로 이동할 권한이 없습니다."
        case .trashNotConfirmed:
            return "macOS에서 이 항목의 휴지통 이동 결과를 확인할 수 없습니다."
        case .userLocked:
            return "Finder에서 이 앱에 파일 잠금이 설정되어 있습니다."
        case .systemLocked:
            return "macOS가 이 앱을 시스템 잠금으로 보호하고 있습니다."
        case .readOnlyVolume:
            return "이 앱은 읽기 전용 볼륨에 있습니다."
        case .folderWriteDenied:
            return "현재 계정으로는 이 앱이 있는 폴더에 쓸 수 없습니다."
        case .appManagementCheck:
            return "설치 폴더에는 쓰기 권한이 있지만 macOS가 이동을 거부했습니다. 앱 관리 승인을 확인하세요."
        case .finderAutomationDenied:
            return "macOS가 어썸앱삭제기의 Finder 자동화 요청을 허용하지 않았습니다."
        case .finderMoveCancelled:
            return "Finder에서 휴지통 이동을 취소했습니다."
        case .finderMoveFailed(let code):
            return code.map { "Finder가 휴지통 이동을 완료하지 못했습니다. (오류 \($0))" }
                ?? "Finder가 휴지통 이동을 완료하지 못했습니다."
        }
    }

    var offersRecovery: Bool {
        switch self {
        case .running, .permissionDenied, .userLocked, .systemLocked, .readOnlyVolume,
             .folderWriteDenied, .appManagementCheck, .finderAutomationDenied, .finderMoveFailed:
            true
        case .protectedLocation, .changed, .trashNotConfirmed, .finderMoveCancelled:
            false
        }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let underlying = error as NSError
        switch (underlying.domain, underlying.code) {
        case (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue),
             (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
             (NSPOSIXErrorDomain, Int(EPERM)),
             (NSPOSIXErrorDomain, Int(EACCES)),
             (NSOSStatusErrorDomain, Int(permErr)),
             (NSOSStatusErrorDomain, Int(afpAccessDenied)):
            return true
        default:
            guard let cause = underlying.userInfo[NSUnderlyingErrorKey] as? NSError, cause !== underlying else {
                return false
            }
            return isPermissionError(cause)
        }
    }
}

struct ApplicationCatalog: Sendable {
    typealias AppRecycler = @Sendable (URL) async throws -> URL?

    private let roots: [URL]
    private let ownBundle: URL?
    private let userLibrary: URL?
    private let recycleApp: AppRecycler

    init(
        roots: [URL], ownBundle: URL?, userLibrary: URL? = nil,
        recycleApp: @escaping AppRecycler = { try ApplicationCatalog.trash($0) }
    ) {
        self.roots = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        self.ownBundle = ownBundle?.standardizedFileURL.resolvingSymlinksInPath()
        self.userLibrary = userLibrary?.standardizedFileURL
        self.recycleApp = recycleApp
    }

    static var standard: Self {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let installDirectories = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)
        ].filter { $0.resolvingSymlinksInPath().path == $0.path }
        return Self(
            roots: installDirectories,
            ownBundle: Bundle.main.bundleURL,
            userLibrary: home.appendingPathComponent("Library", isDirectory: true),
            recycleApp: { try await Self.recycleInWorkspace($0) }
        )
    }

    static func recycleInWorkspace(_ url: URL) async throws -> URL? {
        let destinations = try await NSWorkspace.shared.recycle([url])
        return destinations[url]
    }

    func discover() throws -> [InstalledApp] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        var apps: [URL: InstalledApp] = [:]
        var firstError: Error?

        for root in roots {
            do {
                _ = try root.resourceValues(forKeys: [.isDirectoryKey])
            } catch {
                let nsError = error as NSError
                if nsError.domain != NSCocoaErrorDomain || nsError.code != CocoaError.fileReadNoSuchFile.rawValue {
                    firstError = firstError ?? error
                }
                continue
            }

            guard let entries = fm.enumerator(
                at: root, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, error in
                    firstError = firstError ?? error
                    return true
                }
            ) else { continue }

            for case let url as URL in entries {
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isSymbolicLink == true {
                    continue
                }
                guard values.isDirectory == true else { continue }
                if url.lastPathComponent == "PlaybackEngines",
                   Bundle(url: url.deletingLastPathComponent().appendingPathComponent("Unity.app", isDirectory: true))?
                    .bundleIdentifier == "com.unity3d.UnityEditor5.x" {
                    entries.skipDescendants()
                    continue
                }
                guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { continue }
                entries.skipDescendants()

                guard let identity = try? BundleIdentity.read(at: url),
                      let bundle = Bundle(url: url), let info = bundle.infoDictionary,
                      !isBackgroundHelper(info),
                      let bundleID = bundle.bundleIdentifier, !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let executable = bundle.executableURL?.resolvingSymlinksInPath(),
                      fm.isExecutableFile(atPath: executable.path),
                      (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                if let packageType = info["CFBundlePackageType"], packageType as? String != "APPL" {
                    continue
                }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
                    (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ??
                    url.deletingPathExtension().lastPathComponent
                let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ??
                    (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
                apps[url] = InstalledApp(url: url, name: name, version: version, bundleID: bundleID, identity: identity)
            }
        }

        if apps.isEmpty, let firstError { throw firstError }
        return Array(apps.values)
    }

    private func isBackgroundHelper(_ info: [String: Any]) -> Bool {
        guard info["LSBackgroundOnly"] as? Bool == true else { return false }
        let iconKeys = ["CFBundleIconFile", "CFBundleIconName"]
        let hasAppIcon = info["CFBundleIcons"] != nil ||
            iconKeys.contains { (info[$0] as? String)?.isEmpty == false }
        return !hasAppIcon
    }

    func size(of app: InstalledApp) -> Int64? {
        guard (try? BundleIdentity.read(at: app.url)) == app.identity else { return nil }
        return directorySize(at: app.url)
    }

    func size(of file: RelatedFile) -> Int64? {
        guard hasSameIdentity(file) else { return nil }
        if file.kind.isDirectory {
            return directorySize(at: file.url)
        }
        return (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    private func directorySize(at root: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        var complete = true
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in
                complete = false
                return false
            }
        ) else { return nil }

        var bytes: Int64 = 0
        for case let url as URL in entries {
            if Task.isCancelled { return nil }
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            if values.isSymbolicLink != true, values.isRegularFile == true, let size = values.fileSize {
                bytes += Int64(size)
            }
        }
        return complete ? bytes : nil
    }

    func removalBlockers(_ app: InstalledApp, runningURLs: [URL]) throws -> [RemovalError] {
        let url = try validatedAppURL(app)
        var issues = try fileBlockers(at: url)
        if runningURLs.contains(where: { $0.standardizedFileURL.resolvingSymlinksInPath().path == url.path }) {
            issues.insert(.running, at: 0)
        }
        return issues
    }

    func moveToTrash(_ app: InstalledApp, runningURLs: [URL], recycler: AppRecycler? = nil) async throws -> URL? {
        if let blocker = try removalBlockers(app, runningURLs: runningURLs).first(where: { $0 != .folderWriteDenied }) {
            throw blocker
        }
        let url = try validatedAppURL(app)
        do {
            guard let destination = try await (recycler ?? recycleApp)(url),
                  destination.standardizedFileURL.path != url.path,
                  (try? BundleIdentity.read(at: url)) != app.identity else {
                throw RemovalError.trashNotConfirmed
            }
            return destination
        } catch where (error as? RemovalError) == .permissionDenied || RemovalError.isPermissionError(error) {
            if let blocker = try fileBlockers(at: url).first {
                throw blocker
            }
            let native = error as NSError
            throw RemovalError.appManagementCheck(domain: native.domain, code: native.code)
        }
    }

    func unlockApp(_ app: InstalledApp) throws {
        var url = try validatedAppURL(app)
        guard let blocker = try fileBlockers(at: url).first else { return }
        guard blocker == .userLocked else { throw blocker }
        var values = URLResourceValues()
        values.isUserImmutable = false
        try url.setResourceValues(values)
    }

    private func validatedAppURL(_ app: InstalledApp) throws -> URL {
        let url = app.url.standardizedFileURL
        guard ownBundle?.path != url.path,
              roots.contains(where: { url.pathComponents.starts(with: $0.pathComponents) && url.path != $0.path }) else {
            throw RemovalError.protectedLocation
        }
        guard url.resolvingSymlinksInPath().path == url.path,
              try BundleIdentity.read(at: url) == app.identity else {
            throw RemovalError.changed
        }
        return url
    }

    private func fileBlockers(at url: URL) throws -> [RemovalError] {
        let item = URL(fileURLWithPath: url.path, isDirectory: true)
        let values = try item.resourceValues(forKeys: [.volumeIsReadOnlyKey, .isSystemImmutableKey, .isUserImmutableKey])
        var issues: [RemovalError] = []
        if values.volumeIsReadOnly == true { issues.append(.readOnlyVolume) }
        if values.isSystemImmutable == true { issues.append(.systemLocked) }
        if values.isUserImmutable == true { issues.append(.userLocked) }
        if access(item.deletingLastPathComponent().path, W_OK | X_OK) != 0 {
            issues.append(.folderWriteDenied)
        }
        return issues
    }

    private static func trash(_ url: URL) throws -> URL? {
        var destination: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
            return destination as URL?
        } catch where RemovalError.isPermissionError(error) {
            throw RemovalError.permissionDenied
        }
    }

    func hasOtherInstalledCopy(of app: InstalledApp, at locations: [URL]) -> Bool {
        let appPath = app.url.resolvingSymlinksInPath().path
        return locations.contains { location in
            let path = location.resolvingSymlinksInPath().path
            return path != appPath && FileManager.default.fileExists(atPath: path)
        }
    }

    func relatedFiles(for app: InstalledApp, otherInstallations: [URL]) -> [RelatedFile] {
        guard (try? BundleIdentity.read(at: app.url)) == app.identity,
              !hasOtherInstalledCopy(of: app, at: otherInstallations) else { return [] }
        return RelatedFile.Kind.allCases.compactMap { kind in
            guard let url = relatedPath(for: app, kind: kind),
                  url.resolvingSymlinksInPath().path == url.path,
                  let identity = try? BundleIdentity.read(at: url, isDirectory: kind.isDirectory) else { return nil }
            return RelatedFile(url: url, kind: kind, identity: identity)
        }
    }

    func moveToTrash(
        _ app: InstalledApp, runningURLs: [URL], relatedFiles: [RelatedFile], otherInstallations: [URL],
        recycler: AppRecycler? = nil
    ) async throws -> RemovalResult {
        let destination = try await moveToTrash(app, runningURLs: runningURLs, recycler: recycler)
        guard !relatedFiles.isEmpty else {
            return RemovalResult(appInTrash: destination, relatedInTrash: [], failed: [])
        }

        let checkFailure: String?
        do {
            let current = try discover().filter {
                $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
            }.map(\.url)
            checkFailure = hasOtherInstalledCopy(of: app, at: otherInstallations + current)
                ? "같은 번들 ID를 사용하는 다른 설치본이 있습니다." : nil
        } catch {
            checkFailure = "다른 설치본이 있는지 확인할 수 없습니다."
        }
        if let checkFailure {
            let failed = relatedFiles.map { RelatedRemovalFailure(url: $0.url, reason: checkFailure, needsFinder: false) }
            return RemovalResult(appInTrash: destination, relatedInTrash: [], failed: failed)
        }

        var moved: [URL?] = []
        var failed: [RelatedRemovalFailure] = []

        for file in relatedFiles {
            do {
                guard relatedPath(for: app, kind: file.kind)?.path == file.url.path,
                      file.url.resolvingSymlinksInPath().path == file.url.path,
                      try BundleIdentity.read(at: file.url, isDirectory: file.kind.isDirectory) == file.identity else {
                    throw RemovalError.changed
                }
                moved.append(try Self.trash(file.url))
            } catch {
                let denied = (error as? RemovalError) == .permissionDenied
                let reason: String
                switch error as? RemovalError {
                case .permissionDenied: reason = "이 항목을 이동할 권한이 없습니다."
                case .changed: reason = "선택한 뒤 항목이 없어졌거나 다른 파일로 바뀌었습니다."
                default: reason = error.localizedDescription
                }
                failed.append(RelatedRemovalFailure(url: file.url, reason: reason, needsFinder: denied))
            }
        }

        return RemovalResult(appInTrash: destination, relatedInTrash: moved, failed: failed)
    }

    private func relatedPath(for app: InstalledApp, kind: RelatedFile.Kind) -> URL? {
        let bundleID = app.bundleID
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
        let segments = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        guard let userLibrary, bundleID.utf8.count <= 200, segments.count >= 2,
              segments.allSatisfy({ !$0.isEmpty }),
              bundleID.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        let name = kind == .preferences ? "\(bundleID).plist" : bundleID
        return userLibrary.appendingPathComponent(kind.rawValue, isDirectory: true)
            .appendingPathComponent(name, isDirectory: kind.isDirectory)
    }

    private func hasSameIdentity(_ file: RelatedFile) -> Bool {
        file.url.resolvingSymlinksInPath().path == file.url.path &&
            (try? BundleIdentity.read(at: file.url, isDirectory: file.kind.isDirectory)) == file.identity
    }
}

struct RelatedFile: Identifiable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case caches = "Caches"
        case preferences = "Preferences"
        case applicationSupport = "Application Support"

        var isDirectory: Bool { self != .preferences }
    }

    let url: URL
    let kind: Kind
    fileprivate let identity: BundleIdentity
    var id: URL { url }
}

struct RemovalResult: Sendable {
    let appInTrash: URL?
    let relatedInTrash: [URL?]
    let failed: [RelatedRemovalFailure]
}

struct RelatedRemovalFailure: Sendable {
    let url: URL
    let reason: String
    let needsFinder: Bool
}

fileprivate struct BundleIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: Int
    let birthNanoseconds: Int

    static func read(at url: URL, isDirectory: Bool = true) throws -> Self {
        var details = stat()
        guard lstat(url.path, &details) == 0 else {
            let code = errno
            throw code == EACCES || code == EPERM ? RemovalError.permissionDenied : RemovalError.changed
        }
        let expectedType = isDirectory ? S_IFDIR : S_IFREG
        guard (details.st_mode & S_IFMT) == expectedType else { throw RemovalError.changed }
        return Self(
            device: details.st_dev, inode: details.st_ino,
            birthSeconds: details.st_birthtimespec.tv_sec, birthNanoseconds: details.st_birthtimespec.tv_nsec
        )
    }
}
