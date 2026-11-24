@testable import AgentHubAppUI
import AgentHubContract
import AgentHubCore
import AgentHubUI
import XCTest

@MainActor
final class DraftTransitionIntegrationTests: XCTestCase {
    func testFreshTypedDraftsHaveCleanBaselinesAndDiscardRestoresEveryInput() async throws {
        let app = try await makeModelTestApp(fake: FakeHub())
        for kind in AssetKind.allCases {
            app.editor.beginNewDraft(kind: kind)
            XCTAssertFalse(app.editor.isDirty, "\(kind)")
            let baseline = app.editor.captureTransitionDraft().inputBytes
            app.editor.title = "changed"
            app.editor.body = "changed body"
            app.editor.content = .object(["kind": .string(kind.rawValue), "extra": .string("é")])
            if kind == .skill { app.editor.addSkillFile(relativePath: "run.sh", text: "echo x", executable: true) }
            XCTAssertTrue(app.editor.isDirty)
            XCTAssertTrue(app.editor.discardTransitionDraft(app.editor.captureTransitionDraft()))
            XCTAssertEqual(app.editor.captureTransitionDraft().inputBytes, baseline)
            XCTAssertFalse(app.editor.isDirty)
        }
    }

    func testExactUnicodeEditsInBodyMetadataAndJSONAdvanceVersion() async throws {
        let (app, _) = try await existingDraft(body: "é")
        let original = app.editor.captureTransitionDraft()
        app.editor.body = "e\u{301}"
        XCTAssertTrue(app.editor.isDirty)
        XCTAssertFalse(app.editor.isCurrentTransitionDraft(original))
        app.editor.body = "é"
        XCTAssertFalse(app.editor.isCurrentTransitionDraft(original), "Editing back does not resurrect an old version")
        app.editor.title = "é"
        let metadata = app.editor.captureTransitionDraft()
        app.editor.title = "e\u{301}"
        XCTAssertNotEqual(metadata.inputBytes, app.editor.captureTransitionDraft().inputBytes)
        app.editor.content = .object(["value": .string("é")])
        let content = app.editor.captureTransitionDraft()
        app.editor.content = .object(["value": .string("e\u{301}")])
        XCTAssertFalse(app.editor.isCurrentTransitionDraft(content))
        XCTAssertNotEqual(content.inputBytes, app.editor.captureTransitionDraft().inputBytes)
    }

    func testSelectionAndKindCommitOnlyAfterDispositionAndViewingKeepsDraft() async throws {
        let (app, _) = try await existingDraft()
        let shell = HubShellState()
        app.editor.body = "unsaved"
        let input = app.editor.captureTransitionDraft()
        proposeSharedAssetSelection(ModelTestIDs.otherPromptAsset, model: app, shell: shell)
        XCTAssertEqual(app.browser.selectedID, ModelTestIDs.promptAsset)
        await shell.draftTransitions.resolve(.cancel)
        XCTAssertEqual(app.editor.captureTransitionDraft(), input)
        shell.destination = .activity
        selectAssetKind(.prompt, model: app, shell: shell)
        XCTAssertEqual(shell.draftTransitions.phase, .idle)
        XCTAssertEqual(app.editor.captureTransitionDraft(), input)
        selectAssetKind(.skill, model: app, shell: shell)
        XCTAssertEqual(app.browser.kind, .prompt)
        await shell.draftTransitions.resolve(.cancel)
        XCTAssertEqual(app.browser.kind, .prompt)
        proposeSharedAssetSelection(ModelTestIDs.otherPromptAsset, model: app, shell: shell)
        await shell.draftTransitions.resolve(.discard)
        XCTAssertEqual(app.browser.selectedID, ModelTestIDs.otherPromptAsset)
        XCTAssertEqual(app.editor.assetID, ModelTestIDs.otherPromptAsset)
    }

    func testRealEditorSheetCloseSharesArbiterAndCancelKeepsSheet() async throws {
        let (app, _) = try await existingDraft()
        let shell = HubShellState()
        openAssetEditor(ModelTestIDs.promptAsset, model: app, shell: shell, asSheet: true)
        XCTAssertEqual(shell.editorRequest, .existing(ModelTestIDs.promptAsset))
        app.editor.body = "sheet draft"
        closeAssetDraftSheet(model: app, shell: shell)
        beginNewDraft(model: app, shell: shell)
        XCTAssertEqual(shell.draftTransitions.phase, .choosing(.closeSheet))
        await shell.draftTransitions.resolve(.cancel)
        XCTAssertNotNil(shell.editorRequest)
        XCTAssertEqual(app.editor.body, "sheet draft")
        closeAssetDraftSheet(model: app, shell: shell)
        await shell.draftTransitions.resolve(.discard)
        XCTAssertNil(shell.editorRequest)
        XCTAssertEqual(app.editor.body, "baseline")
    }

    func testEditorPresentationTransfersWithoutLosingDraftAndKindChangeClosesIt() async throws {
        let (app, _) = try await existingDraft()
        let shell = HubShellState()
        shell.destination = .editor
        app.editor.body = "shared input"
        let input = app.editor.captureTransitionDraft()
        openAssetEditor(ModelTestIDs.promptAsset, model: app, shell: shell, asSheet: true)
        XCTAssertEqual(shell.destination, .assets(.prompt))
        XCTAssertNotNil(shell.editorRequest)
        XCTAssertEqual(app.editor.captureTransitionDraft(), input)
        openAssetEditor(ModelTestIDs.promptAsset, model: app, shell: shell, asSheet: false)
        XCTAssertNil(shell.editorRequest)
        XCTAssertEqual(shell.destination, .editor)
        XCTAssertEqual(app.editor.captureTransitionDraft(), input)
        openAssetEditor(ModelTestIDs.promptAsset, model: app, shell: shell, asSheet: true)
        selectAssetKind(.skill, model: app, shell: shell)
        await shell.draftTransitions.resolve(.cancel)
        XCTAssertNotNil(shell.editorRequest)
        XCTAssertEqual(app.browser.kind, .prompt)
        selectAssetKind(.skill, model: app, shell: shell)
        await shell.draftTransitions.resolve(.discard)
        XCTAssertNil(shell.editorRequest)
        XCTAssertEqual(app.browser.kind, .skill)
        XCTAssertNil(app.editor.assetID)
    }

    func testTransitionSaveUsesActualDraftFromOtherPageAndWaitsForRevision() async throws {
        let (app, fake) = try await existingDraft()
        let shell = HubShellState()
        shell.destination = .activity
        app.editor.body = "captured body"
        let gate = DraftResponseGate<Revision>()
        fake.createRevisionHandler = { _ in try await gate.wait() }
        proposeSharedAssetSelection(ModelTestIDs.otherPromptAsset, model: app, shell: shell)
        let saving = Task { await shell.draftTransitions.resolve(.save) }
        await gate.started()
        XCTAssertEqual(app.browser.selectedID, ModelTestIDs.promptAsset)
        beginNewDraft(model: app, shell: shell)
        XCTAssertEqual(shell.draftTransitions.phase, .saving(.switchAsset))
        gate.resume(.success(try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "captured body")))
        await saving.value
        XCTAssertEqual(fake.revisionRequests.count, 1)
        XCTAssertEqual(fake.revisionRequests.first?.content, .object([
            "kind": .string("prompt"), "description": .null, "body": .string("captured body"),
            "variables": .array([.object(["name": .string("topic"), "description": .null, "required": .bool(true)])])
        ]))
        XCTAssertEqual(app.browser.selectedID, ModelTestIDs.otherPromptAsset)
    }

    func testMetadataFailureAndRevisionConflictBothKeepOriginalSelection() async throws {
        for failMetadata in [true, false] {
            let (app, fake) = try await existingDraft()
            let shell = HubShellState()
            app.editor.body = "unsaved body"
            if failMetadata { app.editor.title = "unsaved title" }
            fake.updateAssetResult = .failure(HubClientError.transport("metadata failed"))
            fake.createRevisionResult = .failure(HubClientError.conflict(
                HubServerError(status: 409, code: "STALE_HEAD", message: "Head changed", details: nil)
            ))
            proposeSharedAssetSelection(ModelTestIDs.otherPromptAsset, model: app, shell: shell)
            await shell.draftTransitions.resolve(.save)
            XCTAssertEqual(app.browser.selectedID, ModelTestIDs.promptAsset)
            XCTAssertEqual(app.editor.body, "unsaved body")
            XCTAssertTrue(app.editor.isDirty)
            XCTAssertEqual(fake.revisionRequests.count, failMetadata ? 0 : 1)
            XCTAssertEqual(app.editor.baseRevisionID, ModelTestIDs.revision1)
        }
    }

    func testMetadataAndRevisionMustBothSucceedAndMetadataOnlyDoesNotCreateRevision() async throws {
        for changeBody in [false, true] {
            let (app, fake) = try await existingDraft()
            app.editor.title = "Updated"
            if changeBody { app.editor.body = "updated body" }
            fake.updateAssetResult = .success(try updatedAsset(title: "Updated"))
            fake.createRevisionResult = .success(try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "updated body"))
            let snapshot = app.editor.captureTransitionDraft()
            let complete = await app.editor.saveForTransition(snapshot: snapshot)
            XCTAssertTrue(complete)
            XCTAssertFalse(app.editor.isDirty)
            XCTAssertTrue(app.editor.isCurrentTransitionDraft(snapshot))
            XCTAssertEqual(fake.updateAssetRequests.count, 1)
            XCTAssertEqual(fake.revisionRequests.count, changeBody ? 1 : 0)
        }
    }

    func testMetadataSavedButRevisionFailedPreservesDraftWithoutPretendingRollback() async throws {
        let (app, fake) = try await existingDraft()
        app.editor.title = "Updated"
        app.editor.body = "unsaved body"
        fake.updateAssetResult = .success(try updatedAsset(title: "Updated"))
        fake.createRevisionResult = .failure(HubClientError.transport("revision failed"))
        let complete = await app.editor.saveForTransition(snapshot: app.editor.captureTransitionDraft())
        XCTAssertFalse(complete)
        XCTAssertEqual(app.editor.title, "Updated")
        XCTAssertEqual(app.editor.body, "unsaved body")
        XCTAssertTrue(app.editor.discardTransitionDraft(app.editor.captureTransitionDraft()))
        XCTAssertEqual(app.editor.title, "Updated", "The confirmed metadata write remains the baseline")
        XCTAssertEqual(app.editor.body, "baseline")
        XCTAssertEqual(fake.updateAssetRequests.count, 1)
        XCTAssertEqual(fake.revisionRequests.count, 1)
    }

    func testPartialNewAssetCreationRetainsDraftAndOriginalSelection() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .prompt)
        app.editor.title = "Review"
        app.editor.slug = "review"
        app.editor.body = "new body"
        fake.createAssetResult = .success(try ModelTestFixtures.asset(head: nil))
        fake.createRevisionResult = .failure(HubClientError.transport("revision failed"))
        let shell = HubShellState()
        beginNewDraft(model: app, shell: shell)
        await shell.draftTransitions.resolve(.save)
        XCTAssertEqual(app.editor.assetID, ModelTestIDs.promptAsset)
        XCTAssertEqual(app.editor.body, "new body")
        XCTAssertNil(app.browser.selectedID)
        XCTAssertTrue(app.editor.isDirty)
        XCTAssertEqual(fake.revisionRequests.count, 1)
    }

    func testNewAssetSaveKeepsSessionIdentityAndDoesNotChangeSelectionBeforeAction() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .prompt)
        app.editor.title = "Review"
        app.editor.slug = "review"
        app.editor.body = "new body"
        let revision = try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "new body")
        fake.createAssetResult = .success(try ModelTestFixtures.asset(head: nil))
        fake.createRevisionResult = .success(revision)
        fake.assetResults[ModelTestIDs.promptAsset] = .success(try ModelTestFixtures.asset(head: ModelTestIDs.revision2))
        fake.revisionResults["\(ModelTestIDs.promptAsset)/\(ModelTestIDs.revision2)"] = .success(revision)
        let snapshot = app.editor.captureTransitionDraft()
        let complete = await app.editor.saveForTransition(snapshot: snapshot)
        XCTAssertTrue(complete)
        XCTAssertEqual(app.editor.captureTransitionDraft().sessionID, snapshot.sessionID)
        XCTAssertTrue(app.editor.isCurrentTransitionDraft(snapshot))
        XCTAssertNil(app.browser.selectedID)
        XCTAssertFalse(app.editor.isDirty)
    }

    func testPartialNewAssetRetryAlsoSavesChangedMetadataWithoutLosingItToHeadRead() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .prompt)
        app.editor.title = "Review"
        app.editor.slug = "review"
        app.editor.body = "new body"
        fake.createAssetResult = .success(try ModelTestFixtures.asset(head: nil))
        fake.createRevisionResult = .failure(HubClientError.transport("revision failed"))
        let first = await app.editor.saveForTransition(snapshot: app.editor.captureTransitionDraft())
        XCTAssertFalse(first)
        app.editor.title = "Updated"
        let saved = try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "new body")
        fake.createRevisionResult = .success(saved)
        fake.assetResults[ModelTestIDs.promptAsset] = .success(try ModelTestFixtures.asset(head: ModelTestIDs.revision2))
        fake.revisionResults["\(ModelTestIDs.promptAsset)/\(ModelTestIDs.revision2)"] = .success(saved)
        fake.updateAssetResult = .success(try updatedAsset(title: "Updated"))
        let complete = await app.editor.saveForTransition(snapshot: app.editor.captureTransitionDraft())
        XCTAssertTrue(complete)
        XCTAssertEqual(app.editor.title, "Updated")
        XCTAssertEqual(fake.updateAssetRequests.count, 1)
        XCTAssertEqual(fake.updateAssetRequests.first?.title, "Updated")
        XCTAssertEqual(fake.revisionRequests.count, 2, "One explicit retry, no automatic retry")
        XCTAssertFalse(app.editor.isDirty)
    }

    func testUserEditsDuringSaveOrConfirmationReadPreserveNewerDraftAndBlockAction() async throws {
        for duringConfirmation in [false, true] {
            let fake = FakeHub()
            let app = try await makeModelTestApp(fake: fake)
            app.editor.beginNewDraft(kind: .prompt)
            app.editor.title = "Review"
            app.editor.slug = "review"
            app.editor.body = "captured"
            let revision = try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "captured")
            let asset = try ModelTestFixtures.asset(head: ModelTestIDs.revision2)
            fake.createAssetResult = .success(try ModelTestFixtures.asset(head: nil))
            fake.createRevisionResult = .success(revision)
            fake.assetResults[asset.id.raw] = .success(asset)
            fake.revisionResults["\(asset.id.raw)/\(revision.id.raw)"] = .success(revision)
            let revisionGate = DraftResponseGate<Revision>()
            let assetGate = DraftResponseGate<Asset>()
            if duringConfirmation { fake.assetHandler = { _ in try await assetGate.wait() } }
            else { fake.createRevisionHandler = { _ in try await revisionGate.wait() } }
            let shell = HubShellState()
            beginNewDraft(model: app, shell: shell)
            let saving = Task { await shell.draftTransitions.resolve(.save) }
            if duringConfirmation { await assetGate.started() }
            else { await revisionGate.started() }
            XCTAssertTrue(app.editor.isSaving)
            app.editor.body = "newer body"
            app.editor.title = "newer title"
            if duringConfirmation { assetGate.resume(.success(asset)) }
            else { revisionGate.resume(.success(revision)) }
            await saving.value
            XCTAssertEqual(app.editor.body, "newer body")
            XCTAssertEqual(app.editor.title, "newer title")
            XCTAssertNil(app.browser.selectedID)
            XCTAssertTrue(app.editor.isDirty)
            XCTAssertEqual(shell.draftTransitions.phase, .idle)
        }
    }

    func testOldSaveResultCannotExecuteAfterDraftSessionWasReplaced() async throws {
        let (app, fake) = try await existingDraft()
        let gate = DraftResponseGate<Revision>()
        fake.createRevisionHandler = { _ in try await gate.wait() }
        app.editor.body = "captured"
        let shell = HubShellState()
        proposeSharedAssetSelection(ModelTestIDs.otherPromptAsset, model: app, shell: shell)
        let saving = Task { await shell.draftTransitions.resolve(.save) }
        await gate.started()
        app.editor.beginNewDraft(kind: .rule)
        let replacement = app.editor.captureTransitionDraft()
        gate.resume(.success(try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "captured")))
        await saving.value
        XCTAssertEqual(app.editor.captureTransitionDraft(), replacement)
        XCTAssertEqual(app.browser.selectedID, ModelTestIDs.promptAsset)
    }

    func testCanonicallyEquivalentMetadataEditDuringSaveIsRetainedAndNeverAdmitted() async throws {
        let (app, fake) = try await existingDraft()
        app.editor.title = "é"
        let gate = DraftResponseGate<Asset>()
        fake.updateAssetHandler = { _ in try await gate.wait() }
        let shell = HubShellState()
        proposeSharedAssetSelection(ModelTestIDs.otherPromptAsset, model: app, shell: shell)
        let saving = Task { await shell.draftTransitions.resolve(.save) }
        await gate.started()
        app.editor.title = "e\u{301}"
        gate.resume(.success(try updatedAsset(title: "é")))
        await saving.value
        XCTAssertEqual(Array(app.editor.title.utf8), Array("e\u{301}".utf8))
        XCTAssertEqual(app.browser.selectedID, ModelTestIDs.promptAsset)
        XCTAssertTrue(app.editor.isDirty)
        XCTAssertTrue(fake.revisionRequests.isEmpty)
    }

    func testCancellationAfterRevisionAcknowledgementDoesNotCommitSelection() async throws {
        let (app, fake) = try await existingDraft()
        app.editor.body = "captured"
        let gate = DraftResponseGate<Revision>()
        fake.createRevisionHandler = { _ in try await gate.wait() }
        let shell = HubShellState()
        proposeSharedAssetSelection(ModelTestIDs.otherPromptAsset, model: app, shell: shell)
        let saving = Task { await shell.draftTransitions.resolve(.save) }
        await gate.started()
        saving.cancel()
        gate.resume(.success(try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "captured")))
        await saving.value
        XCTAssertEqual(app.browser.selectedID, ModelTestIDs.promptAsset)
        XCTAssertEqual(app.editor.body, "captured")
        XCTAssertTrue(app.editor.revisionSaved, "Confirmed server writes remain acknowledged")
        XCTAssertEqual(fake.revisionRequests.count, 1)
        XCTAssertEqual(shell.draftTransitions.phase, .idle)
    }

    func testSkillExecutableChangeAdvancesSnapshotAndDiscardRestoresFiles() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .skill)
        let baseline = app.editor.captureTransitionDraft()
        app.editor.addSkillFile(relativePath: "run.sh", text: "echo run", executable: false)
        let withScript = app.editor.captureTransitionDraft()
        app.editor.setSkillExecutable(relativePath: "run.sh", executable: true)
        XCTAssertFalse(app.editor.isCurrentTransitionDraft(withScript))
        XCTAssertNotEqual(app.editor.captureTransitionDraft().inputBytes, withScript.inputBytes)
        XCTAssertTrue(app.editor.discardTransitionDraft(app.editor.captureTransitionDraft()))
        XCTAssertEqual(app.editor.captureTransitionDraft().inputBytes, baseline.inputBytes)
        XCTAssertEqual(app.editor.skillFiles.map(\.relativePath), ["SKILL.md"])
    }

    private func existingDraft(body: String = "baseline") async throws -> (AppModel, FakeHub) {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [asset])
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(try ModelTestFixtures.promptRevision(body: body))
        await app.browser.load()
        app.browser.selectedID = asset.id.raw
        await app.editor.load(assetID: asset.id.raw)
        return (app, fake)
    }

    private func updatedAsset(title: String) throws -> Asset {
        try modelDecode(Asset.self, [
            "id": ModelTestIDs.promptAsset, "kind": "prompt", "slug": "review", "title": title,
            "description": NSNull(), "tags": ["prompt"], "favorite": false,
            "headRevisionId": ModelTestIDs.revision1, "source": NSNull(),
            "createdAt": ModelTestFixtures.timestamp, "updatedAt": ModelTestFixtures.timestamp
        ])
    }
}

@MainActor
private final class DraftResponseGate<Value: Sendable> {
    private var response: CheckedContinuation<Value, Error>?
    private var start: CheckedContinuation<Void, Never>?
    func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            response = continuation
            start?.resume()
            start = nil
        }
    }
    func started() async {
        if response != nil { return }
        await withCheckedContinuation { start = $0 }
    }
    func resume(_ result: Result<Value, Error>) { response?.resume(with: result); response = nil }
}
