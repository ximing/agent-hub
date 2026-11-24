import AgentHubContract
import AgentHubUI
import SwiftUI

@MainActor
func prepareDraftTransitions(model: AppModel, shell: HubShellState) {
    guard !shell.didConfigureDraftTransitions else { return }
    shell.didConfigureDraftTransitions = true
    shell.draftTransitions.configure(
        isDirty: { model.editor.isDirty },
        isSaving: { [weak shell] in model.editor.isSaving || shell?.isSaving == true || shell?.isChangingSession == true },
        capture: { model.editor.captureTransitionDraft() },
        save: { [weak shell] snapshot in
            guard let shell else { return false }
            let editor = model.editor
            shell.isSaving = true
            shell.saveFailure = nil
            shell.saveStatus = nil
            defer { shell.isSaving = false }
            let complete = await editor.saveForTransition(snapshot: snapshot)
            shell.saveFailure = editor.failure
            if !complete, shell.saveFailure == nil {
                shell.saveStatus = "草稿已变化或保存未完整完成；原草稿与选择保留。"
            }
            return complete
        },
        isCurrent: { model.editor.isCurrentTransitionDraft($0) },
        discard: { model.editor.discardTransitionDraft(model.editor.captureTransitionDraft()) }
    )
}

@MainActor
func proposeSharedAssetSelection(_ id: String, model: AppModel, shell: HubShellState) {
    guard id != model.browser.selectedID else { return }
    prepareDraftTransitions(model: model, shell: shell)
    shell.draftTransitions.request(.switchAsset) {
        shell.editorRequest = nil
        model.editor.select(assetID: id)
        model.browser.selectedID = id
        shell.saveFailure = nil
        shell.saveStatus = nil
    }
}

@MainActor
func openAssetEditor(_ id: String, model: AppModel, shell: HubShellState, asSheet: Bool) {
    prepareDraftTransitions(model: model, shell: shell)
    let open: @MainActor () -> Void = {
        model.browser.selectedID = id
        if asSheet {
            shell.destination = .assets(model.browser.kind)
            shell.editorRequest = .existing(id)
        } else {
            shell.editorRequest = nil
            shell.destination = .editor
        }
    }
    guard !shell.draftTransitions.isPending, !model.editor.isSaving else { return }
    if model.editor.assetID == id {
        open()
    } else {
        shell.draftTransitions.request(.switchAsset) {
            model.editor.select(assetID: id)
            open()
        }
    }
}

@MainActor
func closeAssetDraftSheet(model: AppModel, shell: HubShellState) {
    guard shell.editorRequest != nil else { return }
    prepareDraftTransitions(model: model, shell: shell)
    shell.draftTransitions.request(.closeSheet) { shell.editorRequest = nil }
}

@MainActor
func requestSessionChange(model: AppModel, shell: HubShellState, action: @escaping @MainActor () async -> Void) {
    prepareDraftTransitions(model: model, shell: shell)
    shell.draftTransitions.request(.sessionChange) {
        shell.editorRequest = nil
        shell.presentsPromptUse = false
        shell.presentsDeployment = false
        shell.saveFailure = nil
        shell.saveStatus = nil
        shell.isChangingSession = true
        Task {
            defer { shell.isChangingSession = false }
            await action()
        }
    }
}

struct DraftTransitionPrompt: ViewModifier {
    let transitions: DraftTransitionCoordinator

    func body(content: Content) -> some View {
        content.background(DraftTransitionAlertHost(transitions: transitions, phase: transitions.phase))
    }
}
