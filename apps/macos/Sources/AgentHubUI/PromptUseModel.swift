import AgentHubContract
import Foundation

/// Loads the selected Prompt's real Head for a one-time variable fill and copy.
/// It deliberately does not read or mutate the shared new-Prompt draft.
@MainActor
@Observable
public final class PromptUseModel {
    public private(set) var assetID: String?
    public private(set) var asset: Asset?
    public private(set) var revision: Revision?
    public private(set) var phase: BrowserPhase = .idle
    public private(set) var failure: PresentedFailure?
    public private(set) var body = ""
    public private(set) var variables: [VariableDraft] = []
    public private(set) var copyText: String?
    public private(set) var copyCount = 0
    public private(set) var copyBlocked: [String] = []

    private let reader: AssetEditorModel
    private var requestID = 0
    private let reads = ReadTaskSlot()

    public init(editor: AssetEditorModel) {
        self.reader = editor.makeReadModel()
    }

    public var canCopy: Bool {
        phase == .ready && asset != nil && revision != nil
    }

    /// Reloads through an independent reader so asset and Head are a matched server response.
    /// Any in-flight or previous content is cleared before loading and cannot be copied.
    public func load(assetID: String?) async {
        cancelReads()
        let normalized = assetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = normalized?.isEmpty == true ? nil : normalized
        requestID += 1
        let request = requestID
        self.assetID = selected
        asset = nil
        revision = nil
        body = ""
        variables = []
        copyText = nil
        copyBlocked = []
        failure = nil
        phase = .loading

        guard let selected else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个 Prompt 资产。", status: nil))
            return
        }

        let read = reads.start { [reader] in
            await reader.load(assetID: selected)
            try Task.checkCancellation()
        }
        defer {
            reads.finish(read.id)
            if requestID == request, phase == .loading { phase = .idle }
        }
        do {
            try await read.value { [weak self] in
                guard let self, self.requestID == request, self.reads.isCurrent(read.id) else { return }
                self.cancelReads()
            }
        } catch {
            guard requestID == request else { return }
            if let presented = HubFailureMap.presentRead(error) { fail(presented) }
            return
        }
        guard requestID == request, self.assetID == selected else { return }
        guard reader.phase != .idle else { return }
        if let failure = reader.failure {
            fail(failure)
            return
        }
        guard reader.lastLoadSucceeded else { return }
        guard let loadedAsset = reader.asset,
              loadedAsset.id.raw == selected,
              loadedAsset.kind.raw == AssetKind.prompt.rawValue
        else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "当前选中项不是可读取的 Prompt。", status: nil))
            return
        }
        guard let headID = loadedAsset.headRevisionId?.raw,
              let loadedRevision = reader.headRevision,
              loadedRevision.id.raw == headID,
              loadedRevision.assetId.raw == selected,
              case let .prompt(content) = loadedRevision.content
        else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "当前 Prompt 没有可读取的真实 Head Revision，不能复制。", status: nil))
            return
        }
        asset = loadedAsset
        revision = loadedRevision
        body = content.body
        variables = content.variables.map {
            VariableDraft(name: $0.name, value: "", required: $0.required, detail: $0.description, manual: false)
        }
        phase = .ready
        failure = nil
    }

    public func cancelReads() {
        requestID += 1
        reads.cancel()
        if phase == .loading { phase = .idle }
    }

    public func updateValue(name: String, value: String) {
        guard canCopy, let index = variables.firstIndex(where: { $0.name == name }) else { return }
        variables[index].value = value
        copyText = nil
        copyBlocked = []
    }

    public func render() -> PromptRenderResult {
        guard canCopy else { return PromptRenderResult(text: "", missingRequired: []) }
        return PromptText.render(body: body, variables: variables)
    }

    public func requestCopy() {
        copyText = nil
        copyBlocked = []
        guard canCopy else {
            failure = failure ?? PresentedFailure(
                code: "INVALID_REQUEST",
                message: "真实 Prompt Head 尚未读取成功，不能复制。",
                status: nil
            )
            return
        }
        let rendered = PromptText.render(body: body, variables: variables)
        copyBlocked = rendered.missingRequired
        guard rendered.missingRequired.isEmpty else {
            failure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "还有必填变量未填写：\(rendered.missingRequired.joined(separator: ", "))",
                status: nil
            )
            return
        }
        copyText = rendered.text
        copyCount += 1
        failure = nil
    }

    private func fail(_ presented: PresentedFailure) {
        asset = nil
        revision = nil
        body = ""
        variables = []
        copyText = nil
        copyBlocked = []
        failure = presented
        phase = .failed
    }
}
