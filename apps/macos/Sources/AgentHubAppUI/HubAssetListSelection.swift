/// Bridges a filtered native List to the browser's longer-lived business ID.
/// Nil from List (empty space, a hidden row or a temporarily empty reload) does
/// not start a new draft. Only the model's refresh policy or an explicit draft
/// command clears the business selection.
enum HubAssetListSelection {
    static func visibleID(_ selectedID: String?, in visibleIDs: [String]) -> String? {
        guard let selectedID, visibleIDs.contains(selectedID) else { return nil }
        return selectedID
    }

    /// A proposal is inert until the caller commits it, so draft disposition
    /// can be inserted before any business selection changes.
    static func proposedID(_ proposedID: String?, currentID: String?, visibleIDs: [String]) -> String? {
        guard let proposedID, proposedID != currentID, visibleIDs.contains(proposedID) else { return nil }
        return proposedID
    }
}
