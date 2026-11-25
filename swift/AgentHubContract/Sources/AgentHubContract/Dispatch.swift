import Foundation

private struct ValueBox<T: Decodable>: Decodable {
    let value: T
}

public enum ContractDecoder {
    public static func decode(schema: String, jsonValue: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: ["value": jsonValue])
        let decoder = JSONDecoder()
        switch schema {
        case "Id": _ = try decoder.decode(ValueBox<Id>.self, from: data)
        case "Generation": _ = try decoder.decode(ValueBox<Generation>.self, from: data)
        case "Cursor": _ = try decoder.decode(ValueBox<Cursor>.self, from: data)
        case "IsoDateTime": _ = try decoder.decode(ValueBox<IsoDateTime>.self, from: data)
        case "Sha256Hex": _ = try decoder.decode(ValueBox<Sha256Hex>.self, from: data)
        case "AssetPage": _ = try decoder.decode(ValueBox<AssetPage>.self, from: data)
        case "HttpErrorBody": _ = try decoder.decode(ValueBox<HttpErrorBody>.self, from: data)
        case "CliEnvelope": _ = try decoder.decode(ValueBox<CliEnvelope>.self, from: data)
        case "Account": _ = try decoder.decode(ValueBox<Account>.self, from: data)
        case "Me": _ = try decoder.decode(ValueBox<Me>.self, from: data)
        case "AccessToken": _ = try decoder.decode(ValueBox<AccessToken>.self, from: data)
        case "IssueAccessTokenRequest": _ = try decoder.decode(ValueBox<IssueAccessTokenRequest>.self, from: data)
        case "IssueAccessTokenResponse": _ = try decoder.decode(ValueBox<IssueAccessTokenResponse>.self, from: data)
        case "RevokeAccessTokenResponse": _ = try decoder.decode(ValueBox<RevokeAccessTokenResponse>.self, from: data)
        case "Asset": _ = try decoder.decode(ValueBox<Asset>.self, from: data)
        case "CommandContent": _ = try decoder.decode(ValueBox<CommandContent>.self, from: data)
        case "CommandContentRequest": _ = try decoder.decode(ValueBox<CommandContentRequest>.self, from: data)
        case "SkillContent": _ = try decoder.decode(ValueBox<SkillContent>.self, from: data)
        case "SkillContentRequest": _ = try decoder.decode(ValueBox<SkillContentRequest>.self, from: data)
        case "PromptContent": _ = try decoder.decode(ValueBox<PromptContent>.self, from: data)
        case "RuleContent": _ = try decoder.decode(ValueBox<RuleContent>.self, from: data)
        case "RuleContentRequest": _ = try decoder.decode(ValueBox<RuleContentRequest>.self, from: data)
        case "Revision": _ = try decoder.decode(ValueBox<Revision>.self, from: data)
        case "UploadSession": _ = try decoder.decode(ValueBox<UploadSession>.self, from: data)
        case "ProjectPage": _ = try decoder.decode(ValueBox<ProjectPage>.self, from: data)
        case "Project": _ = try decoder.decode(ValueBox<Project>.self, from: data)
        case "Device": _ = try decoder.decode(ValueBox<Device>.self, from: data)
        case "DeviceProject": _ = try decoder.decode(ValueBox<DeviceProject>.self, from: data)
        case "BindingManagementPage": _ = try decoder.decode(ValueBox<BindingManagementPage>.self, from: data)
        case "BindingManagementItem": _ = try decoder.decode(ValueBox<BindingManagementItem>.self, from: data)
        case "Binding": _ = try decoder.decode(ValueBox<Binding>.self, from: data)
        case "BindingRequest": _ = try decoder.decode(ValueBox<BindingRequest>.self, from: data)
        case "DeviceSubscription": _ = try decoder.decode(ValueBox<DeviceSubscription>.self, from: data)
        case "AgentProfile": _ = try decoder.decode(ValueBox<AgentProfile>.self, from: data)
        case "Artifact": _ = try decoder.decode(ValueBox<Artifact>.self, from: data)
        case "InstallationReadiness": _ = try decoder.decode(ValueBox<InstallationReadiness>.self, from: data)
        case "ArtifactDownloadTicket": _ = try decoder.decode(ValueBox<ArtifactDownloadTicket>.self, from: data)
        case "DeploymentPlan": _ = try decoder.decode(ValueBox<DeploymentPlan>.self, from: data)
        case "BeginDeploymentRequest": _ = try decoder.decode(ValueBox<BeginDeploymentRequest>.self, from: data)
        case "BeginDeploymentResponse": _ = try decoder.decode(ValueBox<BeginDeploymentResponse>.self, from: data)
        case "DeploymentReceipt": _ = try decoder.decode(ValueBox<DeploymentReceipt>.self, from: data)
        case "DesiredState": _ = try decoder.decode(ValueBox<DesiredState>.self, from: data)
        case "SyncPage": _ = try decoder.decode(ValueBox<SyncPage>.self, from: data)
        case "Job": _ = try decoder.decode(ValueBox<Job>.self, from: data)
        case "SemanticGapDiagnostic": _ = try decoder.decode(ValueBox<SemanticGapDiagnostic>.self, from: data)
        case "OwnershipBaselineSummary": _ = try decoder.decode(ValueBox<OwnershipBaselineSummary>.self, from: data)
        case "TransactionPreimageSummary": _ = try decoder.decode(ValueBox<TransactionPreimageSummary>.self, from: data)
        default:
            throw ContractDecodingError.unknownSchema(schema)
        }
    }
}
