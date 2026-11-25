import Foundation

extension CodexPreset: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(slot, forKey: .slot)
        try container.encode(label, forKey: .label)
        try container.encode(input, forKey: .input)
    }
}

extension NativeEntry: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(claudeCommand, forKey: .claudeCommand)
        try container.encode(grokCommand, forKey: .grokCommand)
        try container.encode(codexPreset, forKey: .codexPreset)
    }
}

extension CommandParameter: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeNullable(description, forKey: .description)
        try container.encode(required, forKey: .required)
        try container.encode(valueType, forKey: .valueType)
    }
}

extension CommandContent: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("command", forKey: .kind)
        try container.encode(callName, forKey: .callName)
        try container.encodeNullable(description, forKey: .description)
        try container.encodeNullable(argumentHint, forKey: .argumentHint)
        try container.encode(body, forKey: .body)
        try container.encode(parameters, forKey: .parameters)
        try container.encode(invocation, forKey: .invocation)
        try container.encode(disableModelInvocation, forKey: .disableModelInvocation)
        try container.encode(nativeEntry, forKey: .nativeEntry)
        try container.encodeNullable(codexPreset, forKey: .codexPreset)
    }
}

extension CommandContentRequest: Encodable {
    public func encode(to encoder: Encoder) throws { try content.encode(to: encoder) }
}

extension RequiredSemantics: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(invocation, forKey: .invocation)
        try container.encode(toolAuthorization, forKey: .toolAuthorization)
        try container.encode(subAgent, forKey: .subAgent)
        try container.encode(dynamicPreprocess, forKey: .dynamicPreprocess)
    }
}

extension OptionalExtension: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        try container.encodeNullable(value, forKey: .value)
        try container.encodeNullable(source, forKey: .source)
        try container.encode(unresolved, forKey: .unresolved)
    }
}

extension SkillFile: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(relativePath, forKey: .relativePath)
        try container.encode(byteLength, forKey: .byteLength)
        try container.encode(digest, forKey: .digest)
        try container.encode(mediaType, forKey: .mediaType)
        try container.encode(executable, forKey: .executable)
        try container.encodeNullable(text, forKey: .text)
    }
}

extension SkillContent: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("skill", forKey: .kind)
        try container.encode(description, forKey: .description)
        try container.encode(requiredSemantics, forKey: .requiredSemantics)
        try container.encode(optionalExtensions, forKey: .optionalExtensions)
        try container.encode(files, forKey: .files)
    }
}

extension SkillContentRequest: Encodable {
    public func encode(to encoder: Encoder) throws { try content.encode(to: encoder) }
}

extension PromptVariable: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeNullable(description, forKey: .description)
        try container.encode(required, forKey: .required)
    }
}

extension PromptContent: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("prompt", forKey: .kind)
        try container.encodeNullable(description, forKey: .description)
        try container.encode(body, forKey: .body)
        try container.encode(variables, forKey: .variables)
    }
}

extension RuleTarget: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(product, forKey: .product)
        try container.encode(nativeEntry, forKey: .nativeEntry)
    }
}

extension PerTargetOption: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(target, forKey: .target)
        try container.encodeNullable(pathPatterns, forKey: .pathPatterns)
        try container.encodeNullablePreserved(matchBase, forKey: .matchBase)
        if let triggerEvents {
            try container.encode(triggerEvents.map(\.raw), forKey: .triggerEvents)
        } else {
            try container.encodeNil(forKey: .triggerEvents)
        }
        try container.encodeNullable(notes, forKey: .notes)
    }
}

extension RuleContent: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("rule", forKey: .kind)
        try container.encode(body, forKey: .body)
        try container.encode(pathPatterns, forKey: .pathPatterns)
        try container.encodePreserved(matchBase, forKey: .matchBase)
        try container.encode(triggerEvents.map(\.raw), forKey: .triggerEvents)
        try container.encodePreserved(scope, forKey: .scope)
        try container.encode(targets, forKey: .targets)
        try container.encode(perTargetOptions, forKey: .perTargetOptions)
    }
}

extension RuleContentRequest: Encodable {
    public func encode(to encoder: Encoder) throws { try content.encode(to: encoder) }
}

extension AssetContent: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case let .command(value): try value.encode(to: encoder)
        case let .skill(value): try value.encode(to: encoder)
        case let .prompt(value): try value.encode(to: encoder)
        case let .rule(value): try value.encode(to: encoder)
        case let .unknown(raw):
            var container = encoder.container(keyedBy: KindKey.self)
            try container.encode(raw, forKey: .kind)
        }
    }
}

extension Account: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeNullable(displayName, forKey: .displayName)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

extension Device: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(userId, forKey: .userId)
        try container.encode(name, forKey: .name)
        try container.encodeNullable(credentialId, forKey: .credentialId)
        try container.encodeNullable(lastSeenAt, forKey: .lastSeenAt)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

extension Me: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(account, forKey: .account)
        try container.encode(devices, forKey: .devices)
    }
}

extension AccessToken: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(userId, forKey: .userId)
        try container.encodeNullable(deviceId, forKey: .deviceId)
        try container.encode(preview, forKey: .preview)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeNullable(revokedAt, forKey: .revokedAt)
    }
}

extension IssueAccessTokenRequest: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(deviceId, forKey: .deviceId)
        try container.encode(label, forKey: .label)
    }
}

extension IssueAccessTokenResponse: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encode(token, forKey: .token)
    }
}

extension RevokeAccessTokenResponse: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(revokedAt, forKey: .revokedAt)
    }
}

extension AssetSource: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeNullable(externalId, forKey: .externalId)
    }
}

extension Asset: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodePreserved(kind, forKey: .kind)
        try container.encodePreserved(storageMode, forKey: .storageMode)
        try container.encodeNullable(externalReference, forKey: .externalReference)
        try container.encode(slug, forKey: .slug)
        try container.encode(title, forKey: .title)
        try container.encodeNullable(description, forKey: .description)
        try container.encode(tags, forKey: .tags)
        try container.encode(favorite, forKey: .favorite)
        try container.encodeNullable(headRevisionId, forKey: .headRevisionId)
        try container.encodeNullable(source, forKey: .source)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension AssetPage: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        try container.encodeNullable(nextCursor, forKey: .nextCursor)
    }
}

extension ManifestEntry: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(relativePath, forKey: .relativePath)
        try container.encode(byteLength, forKey: .byteLength)
        try container.encode(digest, forKey: .digest)
        try container.encode(mediaType, forKey: .mediaType)
        try container.encode(executable, forKey: .executable)
    }
}

extension Revision: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(assetId, forKey: .assetId)
        try container.encodePreserved(kind, forKey: .kind)
        try container.encodeNullable(baseRevisionId, forKey: .baseRevisionId)
        try container.encode(contentDigest, forKey: .contentDigest)
        try container.encodeNullable(sourceObjectKey, forKey: .sourceObjectKey)
        try container.encode(manifest, forKey: .manifest)
        try container.encode(content, forKey: .content)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

extension UploadSession: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(userId, forKey: .userId)
        try container.encodePreserved(state, forKey: .state)
        try container.encodeNullable(baseRevisionId, forKey: .baseRevisionId)
        try container.encode(contentDigest, forKey: .contentDigest)
        try container.encode(byteLength, forKey: .byteLength)
        try container.encode(fileCount, forKey: .fileCount)
        try container.encode(expiresAt, forKey: .expiresAt)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

extension Project: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeNullable(repositoryHint, forKey: .repositoryHint)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension DeviceProject: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(projectId, forKey: .projectId)
        try container.encode(localInstanceId, forKey: .localInstanceId)
        try container.encode(generation, forKey: .generation)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension BindingTarget: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(product, forKey: .product)
        try container.encodePreserved(surface, forKey: .surface)
        try container.encode(nativeEntry, forKey: .nativeEntry)
    }
}

extension RevisionSelector: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(kind, forKey: .kind)
        try container.encodeNullable(revisionId, forKey: .revisionId)
    }
}

extension RevisionSelectorRequest: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind.rawValue, forKey: .kind)
        try container.encodeNullable(revisionId, forKey: .revisionId)
    }
}

extension Binding: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(assetId, forKey: .assetId)
        try container.encodePreserved(scope, forKey: .scope)
        try container.encodeNullable(projectId, forKey: .projectId)
        try container.encode(targets, forKey: .targets)
        try container.encode(revisionSelector, forKey: .revisionSelector)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(generation, forKey: .generation)
        try container.encodeNullable(requiredSemantics, forKey: .requiredSemantics)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension BindingRequest: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(assetId, forKey: .assetId)
        try container.encodePreserved(scope, forKey: .scope)
        try container.encodeNullable(projectId, forKey: .projectId)
        try container.encode(targets, forKey: .targets)
        try container.encode(revisionSelector, forKey: .revisionSelector)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(generation, forKey: .generation)
        try container.encodeNullable(requiredSemantics, forKey: .requiredSemantics)
    }
}

extension DeviceSubscription: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(bindingId, forKey: .bindingId)
        try container.encode(localInstanceIds, forKey: .localInstanceIds)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(generation, forKey: .generation)
        try container.encodeNullable(tombstonedAt, forKey: .tombstonedAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension ProfileEvidence: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(kind, forKey: .kind)
        try container.encodeNullable(ref, forKey: .ref)
        try container.encodeNullable(note, forKey: .note)
    }
}

extension AgentProfile: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encodePreserved(product, forKey: .product)
        try container.encode(surface, forKey: .surface)
        try container.encode(version, forKey: .version)
        try container.encode(adapterVersion, forKey: .adapterVersion)
        try container.encode(generation, forKey: .generation)
        try container.encodePreserved(support, forKey: .support)
        try container.encode(evidence, forKey: .evidence)
        try container.encode(runtimeVerified, forKey: .runtimeVerified)
        try container.encodeNullable(capabilitiesDigest, forKey: .capabilitiesDigest)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension Artifact: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(revisionId, forKey: .revisionId)
        try container.encode(adapterVersion, forKey: .adapterVersion)
        try container.encode(profileKey, forKey: .profileKey)
        try container.encode(digest, forKey: .digest)
        try container.encode(objectKey, forKey: .objectKey)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

extension Job: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(userId, forKey: .userId)
        try container.encodePreserved(type, forKey: .type)
        try container.encodePreserved(status, forKey: .status)
        try container.encode(payload, forKey: .payload)
        try container.encode(attempts, forKey: .attempts)
        try container.encode(runAt, forKey: .runAt)
        try container.encodeNullable(leaseId, forKey: .leaseId)
        try container.encodeNullable(lastError, forKey: .lastError)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension LogicalPath: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(root, forKey: .root)
        try container.encode(relativePath, forKey: .relativePath)
    }
}

extension NodeIdentity: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(device, forKey: .device)
        try container.encode(inode, forKey: .inode)
    }
}

extension ExpectedExistingState: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(kind, forKey: .kind)
        try container.encodeNullable(digest, forKey: .digest)
        try container.encodeNullable(identity, forKey: .identity)
        try container.encodeNullable(mode, forKey: .mode)
        try container.encodeNullable(linkTarget, forKey: .linkTarget)
    }
}

extension OwnerSetMember: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ownerId, forKey: .ownerId)
        try container.encode(generation, forKey: .generation)
        try container.encode(resolvedRevisionId, forKey: .resolvedRevisionId)
        try container.encode(digest, forKey: .digest)
        try container.encode(semantics, forKey: .semantics)
    }
}

extension PlanOperation: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodePreserved(kind, forKey: .kind)
        try container.encode(logicalPath, forKey: .logicalPath)
        try container.encode(expectedExistingState, forKey: .expectedExistingState)
        try container.encodeNullable(outputDigest, forKey: .outputDigest)
        try container.encode(ownerIds, forKey: .ownerIds)
        try container.encodeNullable(artifactId, forKey: .artifactId)
        try container.encodeNullable(adapterDigest, forKey: .adapterDigest)
    }
}

extension SemanticGapDiagnostic: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(reader, forKey: .reader)
        try container.encode(semantic, forKey: .semantic)
        try container.encodePreserved(expression, forKey: .expression)
        try container.encodeNullablePreserved(evidenceKind, forKey: .evidenceKind)
        try container.encode(message, forKey: .message)
        try container.encode(requiredSemantics, forKey: .requiredSemantics)
    }
}

extension GenerationRef: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(generation, forKey: .generation)
    }
}

extension GenerationSnapshot: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bindings, forKey: .bindings)
        try container.encode(subscriptions, forKey: .subscriptions)
        try container.encode(deviceProjects, forKey: .deviceProjects)
        try container.encode(agentProfiles, forKey: .agentProfiles)
    }
}

extension DeploymentPlan: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(localInstanceId, forKey: .localInstanceId)
        try container.encode(planDigest, forKey: .planDigest)
        try container.encode(expiresAt, forKey: .expiresAt)
        try container.encode(ownerSetDigest, forKey: .ownerSetDigest)
        try container.encode(ownerSet, forKey: .ownerSet)
        try container.encode(targetGroupId, forKey: .targetGroupId)
        try container.encode(localMappingGeneration, forKey: .localMappingGeneration)
        try container.encode(rootIdentityDigest, forKey: .rootIdentityDigest)
        try container.encode(generations, forKey: .generations)
        try container.encode(capabilitySnapshotDigest, forKey: .capabilitySnapshotDigest)
        try container.encode(operations, forKey: .operations)
        try container.encode(diagnostics, forKey: .diagnostics)
    }
}

extension OwnershipBaselineSummary: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(baselineId, forKey: .baselineId)
        try container.encode(digest, forKey: .digest)
        try container.encode(originallyPresent, forKey: .originallyPresent)
        try container.encode(logicalPath, forKey: .logicalPath)
        try container.encode(ownerIds, forKey: .ownerIds)
    }
}

extension TransactionPreimageSummary: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preimageId, forKey: .preimageId)
        try container.encode(digest, forKey: .digest)
        try container.encodePreserved(phase, forKey: .phase)
        try container.encode(logicalPath, forKey: .logicalPath)
        try container.encode(capturedAt, forKey: .capturedAt)
    }
}

extension BeginDeploymentRequest: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(planDigest, forKey: .planDigest)
        try container.encode(ownerSetDigest, forKey: .ownerSetDigest)
        try container.encode(generations, forKey: .generations)
        try container.encode(localMappingGeneration, forKey: .localMappingGeneration)
        try container.encode(rootIdentityDigest, forKey: .rootIdentityDigest)
        try container.encodeNullable(ownershipBaseline, forKey: .ownershipBaseline)
        try container.encodeNullable(transactionPreimage, forKey: .transactionPreimage)
    }
}

extension BeginDeploymentResponse: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(attemptId, forKey: .attemptId)
        try container.encode(planId, forKey: .planId)
        try container.encode(acceptedGenerationSnapshot, forKey: .acceptedGenerationSnapshot)
        try container.encode(startBefore, forKey: .startBefore)
        try container.encodePreserved(phase, forKey: .phase)
    }
}

extension ReceiptFileHash: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(logicalPath, forKey: .logicalPath)
        try container.encode(digest, forKey: .digest)
    }
}

extension ReceiptError: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePreserved(code, forKey: .code)
        try container.encode(message, forKey: .message)
        try container.encode(details, forKey: .details)
    }
}

extension DeploymentReceipt: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(planId, forKey: .planId)
        try container.encode(operationId, forKey: .operationId)
        try container.encode(attemptId, forKey: .attemptId)
        try container.encodePreserved(phase, forKey: .phase)
        try container.encode(groupId, forKey: .groupId)
        try container.encode(ownerSetDigest, forKey: .ownerSetDigest)
        try container.encodeNullable(outputDigest, forKey: .outputDigest)
        try container.encode(fileHashes, forKey: .fileHashes)
        try container.encodePreserved(managementState, forKey: .managementState)
        try container.encodePreserved(discoveryState, forKey: .discoveryState)
        try container.encodeNullable(discoverySource, forKey: .discoverySource)
        try container.encodePreserved(runtimeState, forKey: .runtimeState)
        try container.encodeNullable(error, forKey: .error)
        try container.encode(appliedAt, forKey: .appliedAt)
        try container.encodeNullable(ownershipBaseline, forKey: .ownershipBaseline)
        try container.encodeNullable(transactionPreimage, forKey: .transactionPreimage)
    }
}

extension DesiredState: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(cursor, forKey: .cursor)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encode(bindings, forKey: .bindings)
        try container.encode(subscriptions, forKey: .subscriptions)
        try container.encode(deviceProjects, forKey: .deviceProjects)
        try container.encode(agentProfiles, forKey: .agentProfiles)
        try container.encode(artifacts, forKey: .artifacts)
    }
}

extension SyncChange: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sequence, forKey: .sequence)
        try container.encodePreserved(resource, forKey: .resource)
        try container.encodeNullable(resourceId, forKey: .resourceId)
        try container.encodeNullable(revisionId, forKey: .revisionId)
        try container.encodePreserved(op, forKey: .op)
        try container.encode(occurredAt, forKey: .occurredAt)
    }
}

extension SyncPage: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(cursor, forKey: .cursor)
        try container.encode(resetRequired, forKey: .resetRequired)
        try container.encode(more, forKey: .more)
        try container.encode(changes, forKey: .changes)
    }
}

extension HttpErrorBody: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(error, forKey: .error)
    }
}

extension CliEnvelope: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(data, forKey: .data)
        try container.encodeNullable(error, forKey: .error)
        try container.encode(requestId, forKey: .requestId)
    }
}
