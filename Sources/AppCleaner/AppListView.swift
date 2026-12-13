import AppKit
import SwiftUI

// Keep the property wrapper available with SDKs that also expose State as an Xcode macro.
typealias ViewState<Value> = SwiftUI.State<Value>

struct AppListView: View {
    @ViewState private var rows: [AppRow] = []
    @ViewState private var selection: URL?
    @ViewState private var search = ""
    @ViewState private var sortOrder = [KeyPathComparator(\AppRow.name, comparator: .localizedStandard)]
    @ViewState private var isLoading = true
    @ViewState private var isSizing = false
    @ViewState private var isRemoving = false
    @ViewState private var reloadID = UUID()
    @ViewState private var removalPanel: RemovalPanel?
    @ViewState private var confirmedRemoval: RemovalRequest?
    @ViewState private var alert: RemovalNotice?
    @ViewState private var status: String?
    @ViewState private var scanError: String?

    private let catalog: ApplicationCatalog

    init(catalog: ApplicationCatalog = .standard) {
        self.catalog = catalog
    }

    private var visibleRows: [AppRow] {
        rows.filter { $0.app.matches(search) }.sorted(using: sortOrder)
    }

    private var repeatedNames: Set<String> {
        let grouped = Dictionary(grouping: rows) { $0.name.lowercased() }
        return Set(grouped.keys.filter { (grouped[$0]?.count ?? 0) > 1 })
    }

    private var selectedRow: AppRow? {
        rows.first { $0.id == selection && $0.app.matches(search) }
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                listHeader
                Divider()
                listContent
                Divider()
                listFooter
            }
            .frame(minWidth: 470)

            inspector
                .frame(minWidth: 270, idealWidth: 300, maxWidth: 360)
        }
        .searchable(text: $search, placement: .toolbar, prompt: "앱 이름 또는 번들 ID")
        .onChange(of: search) {
            if selectedRow == nil { selection = nil }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    refresh()
                } label: {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
                .help("설치된 앱 목록 새로고침 (⌘R)")
                .keyboardShortcut("r")
                .disabled(isLoading || isRemoving)
            }
        }
        .task(id: reloadID) { await scan() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAfterFinderRemoval()
        }
        .sheet(item: $removalPanel, onDismiss: submitRemoval) { panel in
            switch panel {
            case let .review(app):
                RemovalSheet(app: app, catalog: catalog, otherInstallations: installedCopies(of: app)) { related, useFinder in
                    confirmRemoval(RemovalRequest(app: app, files: related, useFinder: useFinder))
                }
            case let .blocked(request, reason):
                RemovalRecoverySheet(app: request.app, reason: reason, catalog: catalog) {
                    confirmRemoval(RemovalRequest(app: request.app, files: request.files))
                } moveWithFinder: {
                    confirmRemoval(RemovalRequest(app: request.app, files: request.files, useFinder: true))
                }
            }
        }
        .alert(item: $alert) { notice in
            if !notice.finderURLs.isEmpty {
                Alert(
                    title: Text(notice.title),
                    message: Text(notice.message),
                    primaryButton: .default(Text("Finder에서 보기")) {
                        NSWorkspace.shared.activateFileViewerSelecting(notice.finderURLs)
                    },
                    secondaryButton: .cancel(Text("닫기"))
                )
            } else {
                Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("확인")))
            }
        }
    }

    private var listHeader: some View {
        HStack {
            Text("설치된 앱")
                .font(.system(.title2, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !rows.isEmpty {
                Text("\(visibleRows.count.formatted())개")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 17)
    }

    @ViewBuilder
    private var listContent: some View {
        if isLoading {
            ProgressView("설치된 앱을 찾는 중…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let scanError {
            ContentUnavailableView {
                Label("앱을 불러올 수 없음", systemImage: "exclamationmark.circle")
            } description: {
                Text(scanError)
            } actions: {
                Button("다시 시도", action: refresh)
            }
        } else if rows.isEmpty {
            ContentUnavailableView("설치된 앱이 없습니다", systemImage: "app.dashed", description: Text("응용 프로그램 폴더에서 앱을 찾을 수 없습니다."))
        } else if visibleRows.isEmpty {
            ContentUnavailableView("검색 결과가 없습니다", systemImage: "magnifyingglass", description: Text("다른 앱 이름이나 번들 ID를 입력하세요."))
        } else {
            let duplicateNames = repeatedNames
            Table(visibleRows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("앱 이름", value: \.name) { row in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name).lineLimit(1)
                            if duplicateNames.contains(row.name.lowercased()) {
                                let location = (row.id.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                                Text(location)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .help(location)
                            }
                        }
                    } icon: {
                        Image(nsImage: row.icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 22, height: 22)
                            .accessibilityHidden(true)
                    }
                }
                .width(min: 150, ideal: 265)

                TableColumn("버전", value: \.version) { row in
                    Text(row.version.isEmpty ? "—" : row.version)
                        .foregroundStyle(.secondary)
                }
                .width(min: 65, ideal: 90, max: .infinity)

                TableColumn("앱 크기", value: \.sortSize) { row in
                    Text(sizeDescription(row))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .width(min: 75, ideal: 105, max: .infinity)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .contextMenu(forSelectionType: URL.self) { _ in
                EmptyView()
            } primaryAction: { ids in
                guard ids.count == 1, let id = ids.first else { return }
                reviewRemoval(for: id)
            }
            .accessibilityLabel("설치된 앱")
        }
    }

    private var listFooter: some View {
        HStack(spacing: 8) {
            if isRemoving {
                ProgressView().controlSize(.small)
                Text("선택한 항목을 휴지통으로 이동 중")
            } else if isSizing {
                ProgressView().controlSize(.small)
                Text("앱 크기 계산 중")
            } else if let status {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(status)
            } else {
                Text("응용 프로그램 폴더")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 32)
    }

    @ViewBuilder
    private var inspector: some View {
        if let row = selectedRow {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(nsImage: row.icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 64, height: 64)
                            .accessibilityHidden(true)
                        Text(row.name)
                            .font(.system(.title, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                            .textSelection(.enabled)
                    }
                    Divider()
                    metadata("설치 위치", row.id.path)
                    if !row.version.isEmpty { metadata("버전", row.version) }
                    if !row.app.bundleID.isEmpty { metadata("번들 ID", row.app.bundleID) }
                    metadata("앱 크기", sizeDescription(row))
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            reveal(row.id)
                        } label: {
                            Label("Finder에서 보기", systemImage: "folder")
                        }
                        Button(role: .destructive) {
                            reviewRemoval(for: row.id)
                        } label: {
                            Label("휴지통으로 이동…", systemImage: "trash")
                        }
                        .tint(.red)
                        .disabled(isRemoving || isLoading)
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
        } else {
            ContentUnavailableView("앱을 선택하세요", systemImage: "app.badge.checkmark", description: Text("설치 위치와 크기를 확인하고 휴지통으로 이동할 수 있습니다."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func metadata(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.callout).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private func sizeDescription(_ row: AppRow) -> String {
        if let bytes = row.bytes {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return "—"
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func refresh() {
        status = nil
        reloadID = UUID()
    }

    private func scan() async {
        isLoading = true
        isSizing = false
        scanError = nil
        let discovery = Task.detached(priority: .userInitiated) { [catalog] in try catalog.discover() }
        do {
            let apps = try await discovery.value
            guard !Task.isCancelled else { return }
            rows = apps.map { app in
                AppRow(app: app, icon: NSWorkspace.shared.icon(forFile: app.url.path), bytes: nil)
            }
            if let selection, !rows.contains(where: { $0.id == selection }) {
                self.selection = nil
            }
            isLoading = false
            guard !apps.isEmpty else { return }
            isSizing = true
            let sizes = Task.detached(priority: .utility) { [catalog] in
                var result: [URL: Int64] = [:]
                for app in apps {
                    guard !Task.isCancelled else { break }
                    result[app.id] = catalog.size(of: app)
                }
                return result
            }
            let bytes = await withTaskCancellationHandler {
                await sizes.value
            } onCancel: {
                sizes.cancel()
            }
            guard !Task.isCancelled else { return }
            for index in rows.indices { rows[index].bytes = bytes[rows[index].id] }
            isSizing = false
        } catch {
            guard !Task.isCancelled else { return }
            rows = []
            selection = nil
            scanError = error.localizedDescription
            isLoading = false
        }
    }

    private func installedCopies(of app: InstalledApp) -> [URL] {
        guard !app.bundleID.isEmpty else { return [] }
        let scanned = rows.filter {
            $0.app.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
        }.map(\.id)
        return scanned + NSWorkspace.shared.urlsForApplications(withBundleIdentifier: app.bundleID)
    }

    private func reviewRemoval(for id: URL) {
        guard !isLoading, !isRemoving, removalPanel == nil,
              let row = rows.first(where: { $0.id == id }) else { return }
        removalPanel = .review(row.app)
    }

    private func submitRemoval() {
        guard let request = confirmedRemoval else { return }
        confirmedRemoval = nil
        Task { await remove(request) }
    }

    private func confirmRemoval(_ request: RemovalRequest) {
        confirmedRemoval = request
        removalPanel = nil
    }

    private func refreshAfterFinderRemoval() {
        guard case let .blocked(request, _) = removalPanel,
              !FileManager.default.fileExists(atPath: request.app.url.path) else { return }
        removalPanel = nil
        refresh()
    }

    private func remove(_ request: RemovalRequest) async {
        let app = request.app
        let relatedFiles = request.files
        guard !isRemoving, !isLoading, rows.contains(where: { $0.id == app.id }) else { return }
        isRemoving = true
        defer { isRemoving = false }
        do {
            if request.useFinder {
                try await Task.detached(priority: .userInitiated) { try FinderTrash.requestAuthorization() }.value
            }
            let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleURL)
            let otherInstallations = relatedFiles.isEmpty ? [] : installedCopies(of: app)
            let recycler: ApplicationCatalog.AppRecycler?
            if request.useFinder {
                recycler = { try await FinderTrash.move($0) }
            } else {
                recycler = nil
            }
            let result = try await Task.detached(priority: .userInitiated) { [catalog] in
                try await catalog.moveToTrash(
                    app, runningURLs: running, relatedFiles: relatedFiles,
                    otherInstallations: otherInstallations, recycler: recycler
                )
            }.value
            rows.removeAll { $0.id == app.id }
            if selection == app.id { selection = nil }
            let moved = result.relatedInTrash.count
            status = moved > 0
                ? "\(app.name) 앱과 관련 파일 \(moved)개를 휴지통으로 이동했습니다."
                : "\(app.name) 앱을 휴지통으로 이동했습니다."
            if !result.failed.isEmpty {
                let details = result.failed.map { "\($0.url.path)\n\($0.reason)" }.joined(separator: "\n\n")
                alert = RemovalNotice(
                    title: "일부 관련 파일을 이동할 수 없음",
                    message: "앱은 휴지통으로 이동했습니다. 아래 항목은 이 앱에서 이동하지 못했습니다.\n\n\(details)",
                    finderURLs: result.failed.filter(\.needsFinder).map(\.url)
                )
            }
        } catch RemovalError.finderMoveCancelled {
            status = "Finder에서 휴지통 이동을 취소했습니다."
        } catch {
            status = nil
            if let reason = error as? RemovalError, reason.offersRecovery {
                removalPanel = .blocked(request, reason)
            } else {
                alert = RemovalNotice(title: "휴지통으로 이동할 수 없음", message: error.localizedDescription, finderURLs: [])
            }
        }
    }
}

private struct AppRow: Identifiable {
    let app: InstalledApp
    let icon: NSImage
    var bytes: Int64?

    var id: URL { app.id }
    var name: String { app.name }
    var version: String { app.version }
    var sortSize: Int64 { bytes ?? -1 }
}

private struct RemovalNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let finderURLs: [URL]
}

private struct RemovalRequest {
    let app: InstalledApp
    let files: [RelatedFile]
    var useFinder = false
}

private enum RemovalPanel: Identifiable {
    case review(InstalledApp)
    case blocked(RemovalRequest, RemovalError)

    var id: URL {
        switch self {
        case let .review(app): app.id
        case let .blocked(request, _): request.app.id
        }
    }
}
