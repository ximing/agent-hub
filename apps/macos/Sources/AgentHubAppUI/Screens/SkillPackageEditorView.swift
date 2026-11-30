import AppKit
import AgentHubCore
import AgentHubUI
import SwiftUI

/// Skill directory editor. Preview is the draft itself: it is not an asset and not a deployment.
struct SkillPackageEditorSection: View {
    @Environment(\.hubPalette) private var palette

    let editor: AssetEditorModel
    var readOnly = false
    @State private var newRelativePath = ""
    @State private var newFileExecutable = false
    @State private var isImportingGitHub = false

    var body: some View {
        HubSection(title: "技能包", label: "Skill 目录草稿与预览") {
            if !readOnly { intake }
            Text(readOnly ? "由本机插件拉取的只读预览，内容未上传到云端。" : "保存前先看这份预览。预览不是资产，也不是部署。从文件夹选择只把内容复制进草稿，不会写回该目录，也不会做发现扫描。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let message = editor.skillIntakeMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(palette.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(alignment: .top, spacing: 12) {
                fileTree
                    .frame(minWidth: 220, maxWidth: 280, alignment: .topLeading)
                parsedFrontmatter
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            issues
            selectedFile
            if !readOnly { fileActions }
        }
    }

    private var intake: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("从文件夹选择…") { chooseDirectory() }
                .accessibilityLabel("从文件夹选择技能根")
            HStack(alignment: .bottom, spacing: 8) {
                HubInput("GitHub 技能链接", text: Bindable(editor).githubSkillURL)
                    .textFieldStyle(HubInputStyle())
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("GitHub 技能链接")
                Button(isImportingGitHub ? "正在导入…" : "从 GitHub 导入") {
                    Task { await importGitHub() }
                }
                .frame(minWidth: 112)
                .disabled(isImportingGitHub || editor.githubSkillURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let sourceURL = editor.importedGitHubSourceURL {
                HStack(spacing: 6) {
                    HubBadge(title: "已记录上游源", tone: .success, systemImage: "arrow.triangle.branch")
                    Text("保存后将关联 \(GitHubSkillUpstreamSource.shortDisplayLabel(for: sourceURL))，支持客户端定时同步。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }
        }
    }

    private var fileTree: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("目录")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if editor.skillFiles.isEmpty {
                        Text("没有文件")
                            .foregroundStyle(palette.secondaryText)
                    }
                    ForEach(editor.skillFiles, id: \.relativePath) { file in
                        Button {
                            editor.selectedSkillPath = file.relativePath
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(file.relativePath)
                                    .font(.body.monospaced())
                                    .foregroundStyle(palette.text)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Text("\(file.byteLength) 字节")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                if file.executable {
                                    Text("可执行")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(palette.selectionText)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                editor.selectedSkillPath == file.relativePath ? palette.selection : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(accessibilityLabel(for: file))
                    }
                }
            }
            .frame(maxHeight: 240)
        }
    }

    private var parsedFrontmatter: some View {
        let frontmatter = editor.skillFrontmatter
        return VStack(alignment: .leading, spacing: 6) {
            Text("SKILL.md 解析")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            labeled("name", frontmatter.name ?? "—")
            labeled("description", frontmatter.description ?? "—")
            labeled(
                "disable-model-invocation",
                frontmatter.disableModelInvocation.map { $0 ? "true" : "false" } ?? "未设置"
            )
            Text("正文")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text(frontmatter.body.isEmpty ? "（空）" : frontmatter.body)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
                .padding(8)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var issues: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("校验")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            if editor.skillIssues.isEmpty {
                Text("没有校验问题。")
                    .font(.callout)
                    .foregroundStyle(palette.success)
            } else {
                ForEach(Array(editor.skillIssues.enumerated()), id: \.offset) { _, issue in
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var selectedFile: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Text("选中文件原文 · \(editor.selectedSkillPath)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if !readOnly {
                    Toggle("可执行", isOn: executableBinding)
                        .toggleStyle(HubCheckboxStyle())
                        .fixedSize()
                        .disabled(!hasSelectedFile)
                    Button("删除文件", role: .destructive) {
                        editor.removeSkillFile(relativePath: editor.selectedSkillPath)
                    }
                    .disabled(!hasSelectedFile)
                }
            }
            if readOnly {
                Text(selectedFileText.wrappedValue).font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("选中文件原文，只读")
            } else {
                HubTextArea(text: selectedFileText)
                    .accessibilityLabel("选中文件原文")
            }
        }
    }

    private var fileActions: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HubInput("新文件相对路径", text: $newRelativePath, prompt: Text("scripts/run.sh"))
                .textFieldStyle(HubInputStyle())
                .frame(maxWidth: .infinity)
                .accessibilityLabel("新文件相对路径")
            Toggle("可执行", isOn: $newFileExecutable)
                .toggleStyle(HubCheckboxStyle())
                .fixedSize()
                .padding(.bottom, 7)
            Button("添加文件") { addFile() }
                .frame(minWidth: 64)
                .disabled(newRelativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var hasSelectedFile: Bool {
        editor.skillFiles.contains { $0.relativePath == editor.selectedSkillPath }
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func accessibilityLabel(for file: SkillPackageFile) -> String {
        var label = "\(file.relativePath)，\(file.byteLength) 字节"
        if file.executable { label += "，可执行" }
        return label
    }

    private var selectedFileText: Binding<String> {
        if editor.selectedSkillPath == "SKILL.md" {
            return Binding(
                get: { editor.body },
                set: { editor.body = $0 }
            )
        }
        let path = editor.selectedSkillPath
        return Binding(
            get: { editor.skillFiles.first { $0.relativePath == path }?.text ?? "" },
            set: { editor.replaceSkillFile(relativePath: path, text: $0) }
        )
    }

    private var executableBinding: Binding<Bool> {
        Binding(
            get: { editor.skillFiles.first { $0.relativePath == editor.selectedSkillPath }?.executable ?? false },
            set: { editor.setSkillExecutable(relativePath: editor.selectedSkillPath, executable: $0) }
        )
    }

    private func addFile() {
        let path = newRelativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        editor.addSkillFile(relativePath: path, text: "", executable: newFileExecutable)
        if editor.skillIntakeMessage == nil {
            newRelativePath = ""
            newFileExecutable = false
        }
    }

    private func chooseDirectory() {
        do {
            guard let urls = try DirectorySelectionService().select(.init(
                purpose: .skillImport,
                selection: .single,
                initialDirectory: nil,
                prompt: "选择文件夹"
            )), let url = urls.first else { return }
            AccessScope().withAccess(to: [url]) {
                editor.importLocalSkillDirectory(url: url)
            }
        } catch {
            editor.noteSkillIntake(error.localizedDescription)
        }
    }

    private func importGitHub() async {
        isImportingGitHub = true
        defer { isImportingGitHub = false }
        await editor.importGitHubSkill()
    }
}
