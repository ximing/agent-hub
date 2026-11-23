import AppKit
import AgentHubCore
import AgentHubUI
import SwiftUI

/// Skill directory editor. Preview is the draft itself: it is not an asset and not a deployment.
struct SkillPackageEditorSection: View {
    @Environment(\.hubPalette) private var palette

    let editor: AssetEditorModel
    @State private var newRelativePath = ""
    @State private var newFileExecutable = false
    @State private var isImportingGitHub = false

    var body: some View {
        HubSection(title: "技能包", label: "Skill 目录草稿与预览") {
            intake
            Text("保存前先看这份预览。预览不是资产，也不是部署。从文件夹选择只把内容复制进草稿，不会写回该目录，也不会做发现扫描。")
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
            fileActions
        }
    }

    private var intake: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("从文件夹选择…") { chooseDirectory() }
                .accessibilityLabel("从文件夹选择技能根")
            HStack(spacing: 8) {
                TextField("GitHub 技能链接", text: Bindable(editor).githubSkillURL)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("GitHub 技能链接")
                Button(isImportingGitHub ? "正在导入…" : "从 GitHub 导入") {
                    Task { await importGitHub() }
                }
                .disabled(isImportingGitHub || editor.githubSkillURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var fileTree: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("目录")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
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
        VStack(alignment: .leading, spacing: 6) {
            Text("选中文件原文 · \(editor.selectedSkillPath)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            TextEditor(text: selectedFileText)
                .font(.body.monospaced())
                .foregroundStyle(palette.text)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 180)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.controlBorder))
                .accessibilityLabel("选中文件原文")
        }
    }

    private var fileActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("可执行", isOn: executableBinding)
                .toggleStyle(.checkbox)
                .disabled(editor.skillFiles.contains { $0.relativePath == editor.selectedSkillPath } == false)
            HStack(spacing: 8) {
                TextField("相对路径，例如 scripts/run.sh", text: $newRelativePath)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("新文件相对路径")
                Toggle("可执行", isOn: $newFileExecutable)
                    .toggleStyle(.checkbox)
                Button("添加文件") { addFile() }
                    .disabled(newRelativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("删除文件") { editor.removeSkillFile(relativePath: editor.selectedSkillPath) }
            }
        }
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
        let panel = NSOpenPanel()
        panel.title = "选择技能根目录"
        panel.message = "只读取该文件夹并复制进草稿。不会写回，也不会扫描发现页。"
        panel.prompt = "选择文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.startAccessingSecurityScopedResource() else {
            editor.noteSkillIntake("无法取得所选目录的 security-scoped 访问权限。未读取文件夹。")
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        editor.importLocalSkillDirectory(url: url)
    }

    private func importGitHub() async {
        isImportingGitHub = true
        defer { isImportingGitHub = false }
        await editor.importGitHubSkill()
    }
}
