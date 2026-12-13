import AppKit
import SwiftUI

struct RemovalSheet: View {
    let app: InstalledApp
    let catalog: ApplicationCatalog
    let otherInstallations: [URL]
    let confirm: ([RelatedFile], Bool) -> Void
    @ViewState private var issues: [RemovalError] = []
    @ViewState private var checkError: String?
    @ViewState private var checked = false
    @ViewState private var actionMessage: String?

    @Environment(\.dismiss) private var dismiss
    @ViewState private var relatedFiles: [RelatedFile] = []
    @ViewState private var selected: Set<URL> = []
    @ViewState private var sizes: [URL: Int64] = [:]
    @ViewState private var isSearching = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("휴지통으로 이동할 항목 확인")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 4) {
                Label(app.name, systemImage: "app")
                    .font(.headline)
                pathLabel(app.url)
            }
            Divider()

            VStack(alignment: .leading, spacing: 7) {
                Text("삭제 전 점검").font(.headline)
                if let checkError {
                    Text(checkError)
                } else if !checked {
                    ProgressView("확인 중…")
                } else if issues.isEmpty {
                    Label("실행 상태와 파일·설치 폴더 점검을 통과했습니다.", systemImage: "checkmark.circle")
                }
                ForEach(issues.indices, id: \.self) { index in
                    Text(issues[index].localizedDescription)
                }
                Text("앱 관리 승인 여부는 이동을 요청할 때 macOS가 판정합니다.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    if issues.contains(.running) {
                        Button("앱 종료 요청") {
                            refreshChecks()
                            guard checkError == nil, issues.contains(.running) else { return }
                            actionMessage = requestQuit(of: app)
                            refreshChecks()
                        }
                    }
                    if issues.contains(.userLocked) && !issues.contains(.systemLocked) && !issues.contains(.readOnlyVolume) {
                        Button("파일 잠금 해제") {
                            do { try catalog.unlockApp(app); actionMessage = nil }
                            catch { actionMessage = error.localizedDescription }
                            refreshChecks()
                        }
                    }
                    Menu("수동으로 해결") {
                        Button("Finder에서 앱 선택") { NSWorkspace.shared.activateFileViewerSelecting([app.url]) }
                        Button("앱 관리 설정 열기") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AppBundles"),
                               !NSWorkspace.shared.open(url) {
                                actionMessage = "시스템 설정 → 개인정보 보호 및 보안 → 앱 관리를 열어주세요."
                            }
                        }
                    }
                    Button("다시 점검", action: refreshChecks)
                }
                if let actionMessage { Text(actionMessage).font(.caption) }
            }
            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("관련 파일")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if isSearching {
                    ProgressView("관련 파일을 찾는 중…")
                        .controlSize(.small)
                } else if relatedFiles.isEmpty {
                    Text(catalog.hasOtherInstalledCopy(of: app, at: otherInstallations)
                         ? "같은 앱의 다른 설치본이 있어 관련 파일을 보존합니다."
                         : "선택할 수 있는 관련 파일이 없습니다.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(relatedFiles) { file in
                        relatedRow(file)
                    }
                    if relatedFiles.contains(where: { $0.kind == .applicationSupport }) {
                        Text("앱 지원 데이터에 작업 파일이 들어 있을 수 있습니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()
            HStack {
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(
                    issues.contains(.folderWriteDenied) ? "Finder에 휴지통 이동 요청" : selected.isEmpty ? "앱을 휴지통으로 이동" : "앱과 관련 파일 \(selected.count)개 이동",
                    role: .destructive
                ) {
                    confirm(relatedFiles.filter { selected.contains($0.id) }, issues.contains(.folderWriteDenied))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(isSearching || !checked || checkError != nil || issues.contains { $0 != .folderWriteDenied })
            }
        }
        .padding(24)
        .frame(width: 540)
        .onAppear(perform: refreshChecks)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshChecks() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshChecks() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshChecks() }
        .task { await loadFiles() }
    }

    private func refreshChecks() {
        do {
            issues = try catalog.removalBlockers(app, runningURLs: NSWorkspace.shared.runningApplications.compactMap(\.bundleURL))
            checkError = nil
            if !issues.contains(.running) && actionMessage == quitRequestedMessage { actionMessage = nil }
        } catch {
            issues = []
            checkError = error.localizedDescription
        }
        checked = true
    }

    private func relatedRow(_ file: RelatedFile) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Toggle(isOn: Binding(
                    get: { selected.contains(file.id) },
                    set: { enabled in
                        if enabled { selected.insert(file.id) } else { selected.remove(file.id) }
                    }
                )) {
                    Text(title(for: file.kind))
                }
                .toggleStyle(.checkbox)
                Spacer()
                if let bytes = sizes[file.id] {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            pathLabel(file.url).padding(.leading, 20)
        }
    }

    private func pathLabel(_ url: URL) -> some View {
        Text(url.path)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .textSelection(.enabled)
            .help(url.path)
    }

    private func title(for kind: RelatedFile.Kind) -> String {
        switch kind {
        case .caches: "캐시"
        case .preferences: "설정 파일"
        case .applicationSupport: "앱 지원 데이터"
        }
    }

    private func loadFiles() async {
        let files = await Task.detached(priority: .userInitiated) {
            catalog.relatedFiles(for: app, otherInstallations: otherInstallations)
        }.value
        guard !Task.isCancelled else { return }
        relatedFiles = files
        isSearching = false

        let calculation = Task.detached(priority: .utility) {
            var result: [URL: Int64] = [:]
            for file in files {
                guard !Task.isCancelled else { break }
                result[file.id] = catalog.size(of: file)
            }
            return result
        }
        let bytes = await withTaskCancellationHandler {
            await calculation.value
        } onCancel: {
            calculation.cancel()
        }
        guard !Task.isCancelled else { return }
        sizes = bytes
    }
}

struct RemovalRecoverySheet: View {
    let app: InstalledApp
    let reason: RemovalError
    let catalog: ApplicationCatalog
    let retry: () -> Void
    let moveWithFinder: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ViewState private var feedback: String?
    @ViewState private var isWorking = false
    @ViewState private var actionCompleted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: reason == .running ? "power" : "lock.shield")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.headline)
                Text(app.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(reason.localizedDescription)
                .fixedSize(horizontal: false, vertical: true)
            recoveryActions
            if let feedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button("닫기", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button("앱에서 다시 시도", action: retry)
                    .disabled(isWorking)
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    private var title: String {
        switch reason {
        case .running: "실행 중인 앱"
        case .userLocked: "파일 잠금"
        case .systemLocked: "시스템 잠금"
        case .readOnlyVolume: "읽기 전용 볼륨"
        case .folderWriteDenied: "설치 폴더 쓰기 권한"
        case .appManagementCheck: "앱 관리 권한 확인"
        case .finderAutomationDenied: "Finder 자동화 권한 확인"
        case .finderMoveFailed: "Finder에서 휴지통으로 이동할 수 없음"
        default: "휴지통 이동 권한 확인"
        }
    }

    @ViewBuilder
    private var recoveryActions: some View {
        switch reason {
        case .running:
            Button("앱 종료 요청", action: requestAppQuit)
                .buttonStyle(.borderedProminent)
                .disabled(actionCompleted)
        case .userLocked:
            HStack {
                Button("잠금 해제") {
                    performAction(success: "파일 잠금을 해제했습니다. 휴지통 이동을 다시 시도하세요.") {
                        try catalog.unlockApp(app)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || actionCompleted)
                finderButton
            }
        case let .appManagementCheck(domain, code):
            Text("Finder에 선택한 앱의 이동을 요청할 수 있습니다. macOS가 Finder 제어 권한을 요청하면 허용하세요.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                finderMoveButton.buttonStyle(.borderedProminent)
                Menu("앱 관리") {
                    Button("앱 관리 설정 열기", action: openAppManagement)
                    Button("앱 관리 승인 초기화") {
                        performAction(success: "어썸앱삭제기의 앱 관리 승인을 초기화했습니다. 다시 시도한 뒤 macOS의 승인 안내를 확인하세요.") {
                            try AppManagementApproval.reset()
                        }
                    }
                    .disabled(actionCompleted)
                }
                .disabled(isWorking)
                finderButton
            }
            Text("macOS 응답 · \(domain) \(code)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        case .folderWriteDenied, .permissionDenied:
            HStack {
                finderMoveButton.buttonStyle(.borderedProminent)
                finderButton
            }
        case .finderAutomationDenied:
            Text("시스템 설정의 개인정보 보호 및 보안 → 자동화에서 ‘어썸앱삭제기’의 Finder 제어를 허용한 뒤 다시 요청하세요.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("자동화 설정 열기", action: openAutomationSettings)
                    .buttonStyle(.borderedProminent)
                finderMoveButton
                finderButton
            }
        case .finderMoveFailed:
            Text("Finder에서 앱을 선택한 뒤 ⌘⌫를 누르세요. macOS가 요청하면 관리자 승인을 진행하세요.")
                .fixedSize(horizontal: false, vertical: true)
            finderButton.buttonStyle(.borderedProminent)
        default:
            finderButton
        }
    }

    private var finderMoveButton: some View {
        Button("Finder에 휴지통 이동 요청", action: moveWithFinder)
            .disabled(isWorking)
    }

    private var finderButton: some View {
        Button("Finder에서 앱 선택") {
            NSWorkspace.shared.activateFileViewerSelecting([app.url])
        }
        .disabled(isWorking)
    }

    private func requestAppQuit() {
        feedback = requestQuit(of: app)
        actionCompleted = feedback == quitRequestedMessage
    }

    private func performAction(success: String, _ work: @escaping @Sendable () throws -> Void) {
        isWorking = true
        feedback = nil
        Task {
            defer { isWorking = false }
            do {
                try await Task.detached(priority: .userInitiated, operation: work).value
                actionCompleted = true
                feedback = success
            } catch {
                feedback = error.localizedDescription
            }
        }
    }

    private func openAppManagement() {
        openPrivacySettings("Privacy_AppBundles", paneName: "앱 관리")
    }

    private func openAutomationSettings() {
        openPrivacySettings("Privacy_Automation", paneName: "자동화")
    }

    private func openPrivacySettings(_ anchor: String, paneName: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)") else { return }
        openURL(url) { accepted in
            if !accepted {
                feedback = "시스템 설정에서 개인정보 보호 및 보안 → \(paneName)를 열어주세요."
            }
        }
    }
}

private enum AppManagementApproval {
    static func reset() throws {
        guard let identifier = Bundle.main.bundleIdentifier, !identifier.isEmpty else {
            throw ResetError.failed
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "SystemPolicyAppBundles", identifier]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ResetError.failed }
    }

    private enum ResetError: LocalizedError {
        case failed

        var errorDescription: String? {
            "앱 관리 승인을 초기화하지 못했습니다. 시스템 설정에서 앱 관리 권한을 확인하세요."
        }
    }
}

private let quitRequestedMessage = "종료를 요청했습니다. 저장 안내가 나오면 대상 앱에서 처리하세요."

@MainActor
private func requestQuit(of app: InstalledApp) -> String {
    let path = app.url.resolvingSymlinksInPath().path
    let processes = NSWorkspace.shared.runningApplications.filter {
        !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == path
    }
    guard !processes.isEmpty else { return "앱이 종료됐습니다." }
    let responses = processes.map { $0.terminate() }
    return responses.allSatisfy { $0 } ? quitRequestedMessage : "대상 앱에서 직접 종료한 뒤 다시 점검하세요."
}
