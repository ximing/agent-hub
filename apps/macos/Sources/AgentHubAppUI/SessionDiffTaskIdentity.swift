import AgentHubUI

/// A re-login must restart comparison even when revision IDs/digests are equal.
struct SessionDiffTaskIdentity: Hashable {
    let sessionEpoch: UInt64
    let comparison: DiffComparisonIdentity?
}
