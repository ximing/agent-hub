import Foundation
import Observation

/// Automatic-check categories the user can retune in Settings. GitHub upstream
/// keeps its own persisted interval field, so it is not modeled here.
public enum BackgroundCheckCategory: String, CaseIterable, Sendable {
    case cloudInstallations
    case externalSources
}

/// One selectable frequency. Titles stay explicit about the unit.
public struct CheckIntervalOption: Identifiable, Equatable, Sendable {
    public let seconds: Int
    public var id: Int { seconds }

    public init(seconds: Int) {
        self.seconds = seconds
    }

    public var title: String {
        if seconds < 60 { return "每 \(seconds) 秒" }
        if seconds < 3600 { return "每 \(seconds / 60) 分钟" }
        return "每 \(seconds / 3600) 小时"
    }
}

@MainActor
@Observable
public final class BackgroundCheckSettings {
    public static let cloudIntervalOptions: [CheckIntervalOption] = [
        .init(seconds: 30), .init(seconds: 60), .init(seconds: 300), .init(seconds: 900), .init(seconds: 1800),
    ]
    public static let externalIntervalOptions: [CheckIntervalOption] = [
        .init(seconds: 60), .init(seconds: 300), .init(seconds: 900), .init(seconds: 1800), .init(seconds: 3600),
    ]
    public static let defaultCloudSeconds = 30
    public static let defaultExternalSeconds = 60

    public static let standard = BackgroundCheckSettings()

    public private(set) var cloudInstallationSeconds: Int
    public private(set) var externalSourceSeconds: Int
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        cloudInstallationSeconds = Self.read(
            key: HubLocalPreferences.cloudInstallationCheckSeconds,
            options: Self.cloudIntervalOptions.map(\.seconds),
            fallback: Self.defaultCloudSeconds,
            defaults: defaults
        )
        externalSourceSeconds = Self.read(
            key: HubLocalPreferences.externalSourceCheckSeconds,
            options: Self.externalIntervalOptions.map(\.seconds),
            fallback: Self.defaultExternalSeconds,
            defaults: defaults
        )
    }

    /// Only offered options persist. A missing, corrupt or unsupported stored value
    /// falls back to the category default instead of being trusted.
    public func setInterval(seconds: Int, for category: BackgroundCheckCategory) {
        let key: String
        let allowed: [Int]
        switch category {
        case .cloudInstallations:
            key = HubLocalPreferences.cloudInstallationCheckSeconds
            allowed = Self.cloudIntervalOptions.map(\.seconds)
        case .externalSources:
            key = HubLocalPreferences.externalSourceCheckSeconds
            allowed = Self.externalIntervalOptions.map(\.seconds)
        }
        guard allowed.contains(seconds) else { return }
        defaults.set(seconds, forKey: key)
        switch category {
        case .cloudInstallations: cloudInstallationSeconds = seconds
        case .externalSources: externalSourceSeconds = seconds
        }
    }

    public func intervalSeconds(for category: BackgroundCheckCategory) -> Int {
        switch category {
        case .cloudInstallations: cloudInstallationSeconds
        case .externalSources: externalSourceSeconds
        }
    }

    public func options(for category: BackgroundCheckCategory) -> [CheckIntervalOption] {
        switch category {
        case .cloudInstallations: Self.cloudIntervalOptions
        case .externalSources: Self.externalIntervalOptions
        }
    }

    private static func read(key: String, options: [Int], fallback: Int, defaults: UserDefaults) -> Int {
        let raw = defaults.integer(forKey: key)
        guard raw > 0, options.contains(raw) else { return fallback }
        return raw
    }
}

public enum BackgroundCheckWaits {
    /// Waits between completed check rounds in short steps so a reduced interval
    /// takes effect at the next step. An increased interval never extends a wait
    /// that already started. A running check is never interrupted; callers stop
    /// the whole loop on a thrown cancellation, so no duplicate loop can start.
    @MainActor
    public static func wait(intervalSeconds: @MainActor () -> Int,
                            sleep: @Sendable (Int) async throws -> Void,
                            stepSeconds: Int = 10) async throws {
        var remaining = max(0, intervalSeconds())
        while remaining > 0, !Task.isCancelled {
            let step = min(stepSeconds, remaining)
            try await sleep(step)
            remaining = min(remaining - step, max(0, intervalSeconds()))
        }
    }
}
