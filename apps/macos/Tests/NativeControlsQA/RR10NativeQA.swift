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
