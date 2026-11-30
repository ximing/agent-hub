import AppKit
import SwiftUI
import AgentHubContract
import AgentHubCore
import AgentHubUI
@testable import AgentHubAppUI

@main
struct RR10NativeQA {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render-activity" {
            application.setActivationPolicy(.prohibited)
            renderActivityFixtures(at: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render-settings" {
            application.setActivationPolicy(.prohibited)
            let output = CommandLine.arguments[2]
            let finished = RenderFlag()
            Task { @MainActor in
                await renderSettingsFixtures(at: URL(fileURLWithPath: output, isDirectory: true))
                finished.value = true
            }
            // Drain the main run loop so the MainActor fixture task can finish.
            while !finished.value {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }
            return
        }
        application.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1450, height: 880),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.title = "RR-10 Native QA — isolated fake API"
        window.contentView = NSHostingView(rootView: RR10FixtureView())
        window.center()
        window.makeKeyAndOrderFront(nil)
        application.activate(ignoringOtherApps: true)
        application.run()
    }
}

struct RR10FixtureView: View {
    @State private var model: AppModel?
    @State private var shell = HubShellState()
    @State private var dark = false
    @State private var mode = "light"
    @State private var optionalID: String? = nil
    @State private var choice = "first"
    @State private var disabled = false
    @State private var checked = false

    var body: some View {
            let palette = HubPalette.resolve(dark ? .dark : .light)
            VStack(alignment: .leading, spacing: 12) {
                Text("RR-10 隔离测试 · 所有响应来自内存 FakeHub，无网络或真实保存")
                HStack(spacing: 18) {
                    HubRadioGroup(title: "测试外观", selection: $mode,
                        options: [("浅色", "light"), ("深色", "dark"), ("中文长标题测试", "long")])
                    HubSelect(title: "可选值菜单", selection: $optionalID,
                        options: [("未选择", String?.none), ("第一项", Optional("first")), ("中文长选项", Optional("second"))])
                        .frame(width: 230)
                    HubSegmentedControl(title: "测试分段", selection: $choice,
                        options: [("短", "first"), ("较长的中文分段", "second")])
                    Toggle("原生复选框", isOn: $checked)
                }
                .disabled(disabled)
                HStack {
                    Toggle("禁用上述控件", isOn: $disabled)
                    Text("状态：radio=\(mode), menu=\(optionalID ?? "nil"), segment=\(choice), checkbox=\(checked ? "on" : "off")")
                    Spacer()
                    Button("结束测试") { NSApplication.shared.terminate(nil) }
                }
                Divider()
                if let model {
                    MainView(model: model, shell: shell)
                } else { ProgressView("加载内存 fixture") }
            }
            .padding(12)
            .modifier(HubControlTheme())
            .environment(\.hubPalette, palette)
            .tint(palette.accent)
            .preferredColorScheme(dark ? .dark : .light)
            .background(palette.background)
            .foregroundStyle(palette.text)
            .frame(minWidth: 1250, minHeight: 780)
            .onChange(of: mode) { _, value in dark = value == "dark" }
            .task {
                guard model == nil else { return }
                let fake = FakeHub()
                let app = try! await makeModelTestApp(fake: fake)
                let items: [Asset] = (1...44).map { index in
                    try! modelDecode(Asset.self, [
                        "id": String(format: "%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", index),
                        "kind": "prompt", "slug": "qa-asset-\(index)",
                        "title": "测试资产 \(index)", "description": "中文摘要，用于检查选择、分页与滚动",
                        "tags": [], "favorite": index.isMultiple(of: 3),
                        "headRevisionId": NSNull(), "source": NSNull(),
                        "createdAt": ModelTestFixtures.timestamp, "updatedAt": ModelTestFixtures.timestamp
                    ])
                }
                fake.listAssetsHandler = { query in
                    let filtered = query.q == nil ? items : items.filter { $0.title.contains(query.q!) }
                    let offset = Int(query.cursor ?? "0") ?? 0
                    let slice = Array(filtered.dropFirst(offset).prefix(22))
                    return try ModelTestFixtures.assetPage(assets: slice,
                        nextCursor: offset + slice.count < filtered.count ? String(offset + slice.count) : nil)
                }
                for asset in items { fake.assetResults[asset.id.raw] = .success(asset) }
                await app.browser.load()
                model = app
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
    }
}

@MainActor
private func renderActivityFixtures(at directory: URL) {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let palette = HubPalette.resolve(scheme)
            let renderer = ImageRenderer(content: ActivityQAGallery()
                .environment(\.hubPalette, palette)
                .preferredColorScheme(scheme))
            renderer.scale = 2
            guard let image = renderer.nsImage,
                  let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "ActivityQAGallery", code: 1)
            }
            let name = scheme == .light ? "activity-light.png" : "activity-dark.png"
            let output = directory.appendingPathComponent(name)
            try png.write(to: output)
            print(output.path)
        }
    } catch {
        fputs("Activity fixture rendering failed: \(error)\n", stderr)
        exit(1)
    }
}

private final class RenderFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var value: Bool {
        get { lock.withLock { done } }
        set { lock.withLock { done = newValue } }
    }
}

/// Renders the settings pane with the check-frequency section from an in-memory
/// fixture. No live API, no real accounts and no signed build is involved.
@MainActor
private func renderSettingsFixtures(at directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        for scheme in [ColorScheme.light, .dark] {
            let palette = HubPalette.resolve(scheme)
            let pane = SettingsView(model: app, signIn: { _ in }, logout: {}, opensCheckAndUpdates: true)
                .modifier(HubControlTheme())
                .environment(\.hubPalette, palette)
                .preferredColorScheme(scheme)
            let hosting = NSHostingView(rootView: pane)
            hosting.frame = NSRect(x: 0, y: 0, width: 820, height: 640)
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds),
                  hosting.bounds.width > 0 else {
                throw NSError(domain: "SettingsQAGallery", code: 1)
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let png = rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:]) else {
                throw NSError(domain: "SettingsQAGallery", code: 2)
            }
            let name = scheme == .light ? "settings-light.png" : "settings-dark.png"
            let output = directory.appendingPathComponent(name)
            try png.write(to: output)
            print(output.path)
        }
    } catch {
        fputs("Settings fixture rendering failed: \(error)\n", stderr)
        exit(1)
    }
}

private struct ActivityQAGallery: View {
    @Environment(\.hubPalette) private var palette

    private let multiple = BackgroundActivitySnapshot(items: [
        .init(id: "cloud", title: "云端安装与更新", detail: "正在下载并校验 Review Helper 安装包", stage: .downloading),
        .init(id: "github", title: "GitHub 同步", detail: "正在校验并比对 Release Notes", stage: .validating),
        .init(id: "checkout", title: "Skill 检出", detail: "正在写入 Team Handbook · 队列共 2 项", stage: .syncing),
    ])
    private let waiting = BackgroundActivitySnapshot(items: [
        .init(id: "waiting", title: "外部来源安装", detail: "另一个安装任务正在执行，本次未自动重试；请稍后刷新或重试。", stage: .waiting),
    ])

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text("多阶段任务 · 可展开队列")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                BackgroundActivityCard(snapshot: multiple, initiallyExpanded: true)
            }
            .frame(width: 240, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 8) {
                Text("锁等待与短时成功反馈")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                BackgroundActivityCard(snapshot: waiting)
                HubWaitingStatusView(message: "另一个安装任务正在执行，本次未自动重试；请稍后刷新或重试。")
                HStack {
                    Spacer()
                    HubSuccessStatusPill(message: "已是最新版本。")
                }
            }
            .frame(width: 240, alignment: .topLeading)
        }
        .padding(22)
        .frame(width: 570, height: 460, alignment: .topLeading)
        .background(palette.source)
    }
}
