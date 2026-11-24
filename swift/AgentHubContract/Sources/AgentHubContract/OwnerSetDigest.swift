enum OwnerSetDigest {
    static func hex(_ members: [OwnerSetMember]) -> String {
        ContractCanonical.ownerSetDigest(members.map {
            OwnerSetDigestInput(
                ownerId: $0.ownerId.raw,
                generation: $0.generation.raw,
                resolvedRevisionId: $0.resolvedRevisionId.raw,
                digest: $0.digest.raw,
                semantics: $0.semantics
            )
        })
    }
}
