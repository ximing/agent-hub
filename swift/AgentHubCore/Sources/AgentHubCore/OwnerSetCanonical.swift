import AgentHubContract

/// Compatibility entry point for the Contract's canonical owner-set digest.
public enum OwnerSetCanonical {
    public typealias Member = OwnerSetDigestInput

    public static func hex(_ members: [Member]) -> String {
        ContractCanonical.ownerSetDigest(members)
    }
}
