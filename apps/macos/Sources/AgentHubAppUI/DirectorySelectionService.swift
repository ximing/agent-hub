import AppKit
import Foundation

enum DirectorySelectionPurpose {
    case skillImport
    case discoveryRoot
    case projectPathDraft
    case pluginInstall

    var title: String {
        switch self {
        case .skillImport: "选择技能根目录"
        case .discoveryRoot: "选择要授权发现的目录"
        case .projectPathDraft: "选择 worktree 目录"
        case .pluginInstall: "选择插件根目录"
        }
    }

    var message: String {
        switch self {
        case .skillImport: "只读取该文件夹并复制进草稿。不会写回，也不会扫描发现页。"
        case .discoveryRoot: "只记录你选择的目录 URL。点击“扫描所选目录”后才读取内容；不会自动上传。"
        case .projectPathDraft: "可选择一个或多个目录。仅添加本地路径草稿，不扫描、上传或创建映射。"
        case .pluginInstall: "选择包含 provider.json 的插件文件夹。安装前将显示权限与风险确认。"
        }
    }
}

struct DirectorySelectionRequest {
    enum Selection {
        case single
        case multiple
    }

    let purpose: DirectorySelectionPurpose
    let selection: Selection
    let initialDirectory: URL?
    let prompt: String
}

enum DirectoryPanelResult {
    case cancelled
    case selected([URL])
}

/// Only the modal presentation is injectable. Selection does not read a directory,
/// acquire access, mutate drafts or start business operations.
@MainActor
protocol DirectoryPanelPresenting {
    func present(_ request: DirectorySelectionRequest) -> DirectoryPanelResult
}

@MainActor
private struct NativeDirectoryPanel: DirectoryPanelPresenting {
    func present(_ request: DirectorySelectionRequest) -> DirectoryPanelResult {
        let panel = NSOpenPanel()
        panel.title = request.purpose.title
        panel.message = request.purpose.message
        panel.prompt = request.prompt
        panel.directoryURL = request.initialDirectory
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = request.selection == .multiple
        panel.resolvesAliases = false
        guard panel.runModal() == .OK else { return .cancelled }
        return .selected(panel.urls)
    }
}

enum DirectorySelectionError: LocalizedError {
    case multipleSelectionNotAllowed
    case invalidSelection

    var errorDescription: String? {
        switch self {
        case .multipleSelectionNotAllowed: "此用途只允许选择一个目录。未打开目录面板。"
        case .invalidSelection: "目录选择器没有返回符合用途的本机目录 URL。未改变路径，也未读取目录。"
        }
    }
}

@MainActor
struct DirectorySelectionService {
    private let panel: any DirectoryPanelPresenting

    init(panel: any DirectoryPanelPresenting = NativeDirectoryPanel()) {
        self.panel = panel
    }

    /// nil means cancellation; callers commit changes only after a selection.
    /// Keep the original URLs, including their security-scope information.
    func select(_ request: DirectorySelectionRequest) throws -> [URL]? {
        if request.selection == .multiple, request.purpose != .projectPathDraft {
            throw DirectorySelectionError.multipleSelectionNotAllowed
        }
        switch panel.present(request) {
        case .cancelled:
            return nil
        case .selected(let urls):
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL),
                  request.selection == .multiple || urls.count == 1 else {
                throw DirectorySelectionError.invalidSelection
            }
            return urls
        }
    }
}
