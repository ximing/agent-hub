import Foundation

extension AnchoredRoot {
    func advance(attemptID: String, stopAfter: JournalPhase, honorDisable: Bool) throws -> MutationResult {
        if honorDisable && !capabilities.enableAutomaticReplace {
            return .disabled
        }
        try revalidate()
        var record = try loadJournal(attemptID)
        switch record.phase {
        case .committed, .conflict, .aborted:
            return try resultForTerminal(record)
        default:
            break
        }
        // Already parked at the requested crash point. Do not publish on a second call.
        if stopAfter != .committed && record.phase.rank >= stopAfter.rank {
            return try park(record)
        }
        switch record.operation {
        case .replaceFile:
            return try advanceReplace(&record, stopAfter: stopAfter)
        case .deleteFile:
            return try advanceDelete(&record, stopAfter: stopAfter)
        case .switchDirectory:
            return try advanceDirectory(&record, stopAfter: stopAfter)
        }
    }

    private func advanceReplace(_ record: inout JournalRecord, stopAfter: JournalPhase) throws -> MutationResult {
        if record.phase == .prepared {
            record.phase = .aborted
            try saveJournal(record)
            return try park(record)
        }
        if record.phase == .staged {
            try captureUserObject(&record)
            if record.phase == .conflict {
                return try conflictNow(record)
            }
            if let parked = try stopIfNeeded(record, stopAfter: stopAfter) {
                return parked
            }
        }
        if record.phase == .preserved {
            if let terminal = try finishPreservedReplace(&record) {
                return terminal
            }
            if let parked = try stopIfNeeded(record, stopAfter: stopAfter) {
                return parked
            }
        }
        if record.phase == .replaced {
            return try finishReplaced(&record, directory: false)
        }
        return .recoveryRequired(message: "replace attempt \(record.attemptID) phase \(record.phase.rawValue)")
    }

    private func advanceDelete(_ record: inout JournalRecord, stopAfter: JournalPhase) throws -> MutationResult {
        if record.phase == .prepared {
            record.phase = .aborted
            try saveJournal(record)
            return try park(record)
        }
        if record.phase == .staged {
            try captureUserObject(&record)
            if record.phase == .conflict {
                return try conflictNow(record)
            }
            if let parked = try stopIfNeeded(record, stopAfter: stopAfter) {
                return parked
            }
        }
        guard record.phase == .preserved else {
            return .recoveryRequired(message: "delete attempt phase \(record.phase.rawValue)")
        }
        guard let preservedPath = record.preservedRelativePath, try existsNoValidate(preservedPath) else {
            return .recoveryRequired(message: "deleted object is not in the recovery area")
        }
        let actualHash = try hashFile(preservedPath)
        let actual = try identityOf(preservedPath)
        let matches = actualHash == record.expectedSHA256
            && actual.inode == record.expectedInode
            && actual.device == record.expectedDevice
        // A file at the original name appeared after the capture. Never replace it
        // and never move the preserved inode back onto it.
        if try existsNoValidate(record.relativePath) || !matches {
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: nil,
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        }
        record.phase = .committed
        try saveJournal(record)
        return .committed(targetSHA256: actualHash, preserved: try captureIfPresent(preservedPath))
    }

    private func advanceDirectory(_ record: inout JournalRecord, stopAfter: JournalPhase) throws -> MutationResult {
        if record.phase == .prepared {
            record.phase = .aborted
            try saveJournal(record)
            return try park(record)
        }
        if record.phase == .staged {
            if try stagingTreeIsComplete(record) == false {
                record.phase = .conflict
                try saveJournal(record)
                return .conflict(
                    code: .externalWriteConflict,
                    preserved: nil,
                    staged: try captureIfPresent(record.stagedRelativePath),
                    liveSHA256: try liveHashIfFile(record.relativePath)
                )
            }
            try captureUserObject(&record)
            if record.phase == .conflict {
                return try conflictNow(record)
            }
            if let parked = try stopIfNeeded(record, stopAfter: stopAfter) {
                return parked
            }
        }
        if record.phase == .preserved {
            if let terminal = try finishPreservedDirectory(&record) {
                return terminal
            }
            if let parked = try stopIfNeeded(record, stopAfter: stopAfter) {
                return parked
            }
        }
        if record.phase == .replaced {
            return try finishReplaced(&record, directory: true)
        }
        return .recoveryRequired(message: "directory attempt phase \(record.phase.rawValue)")
    }

    /// Moves whatever directory entry is at the user path into the recovery slot.
    /// Does not compare content first: the saved inode is the one actually replaced.
    private func captureUserObject(_ record: inout JournalRecord) throws {
        guard let preservedPath = record.preservedRelativePath else {
            throw FileBackendError(code: .recoveryRequired, message: "journal has no recovery path")
        }
        if try existsNoValidate(preservedPath) {
            record.phase = .preserved
            try saveJournal(record)
            return
        }
        guard try existsNoValidate(record.relativePath) else {
            record.phase = .conflict
            try saveJournal(record)
            return
        }
        try moveReplacingNothing(from: record.relativePath, to: preservedPath)
        record.phase = .preserved
        try saveJournal(record)
    }

    /// Nil means the attempt is now `replaced` and the caller may verify it.
    private func finishPreservedReplace(_ record: inout JournalRecord) throws -> MutationResult? {
        guard let preservedPath = record.preservedRelativePath, try existsNoValidate(preservedPath) else {
            return .recoveryRequired(message: "preserved file missing for \(record.attemptID)")
        }
        let actualHash = try hashFile(preservedPath)
        let actual = try identityOf(preservedPath)
        let matches = actualHash == record.expectedSHA256
            && actual.inode == record.expectedInode
            && actual.device == record.expectedDevice
        if !matches {
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: try captureIfPresent(record.stagedRelativePath),
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        }
        if try existsNoValidate(record.relativePath) {
            let live = try identityOf(record.relativePath)
            if live.device == record.stagedDevice && live.inode == record.stagedInode {
                record.phase = .replaced
                record.publishedDevice = live.device
                record.publishedInode = live.inode
                try saveJournal(record)
                return nil
            }
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: try captureIfPresent(record.stagedRelativePath),
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        }
        guard let publishPath = record.publishRelativePath else {
            return .recoveryRequired(message: "missing publish file")
        }
        do {
            try linkExclusive(from: publishPath, to: record.relativePath)
        } catch let error as FileBackendError where error.code == .externalWriteConflict {
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: try captureIfPresent(record.stagedRelativePath),
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        }
        let published = try identityOf(record.relativePath)
        record.phase = .replaced
        record.publishedDevice = published.device
        record.publishedInode = published.inode
        try saveJournal(record)
        return nil
    }

    /// Nil means the attempt is now `replaced` and the caller may verify it.
    private func finishPreservedDirectory(_ record: inout JournalRecord) throws -> MutationResult? {
        guard let preservedPath = record.preservedRelativePath, try existsNoValidate(preservedPath) else {
            return .recoveryRequired(message: "preserved directory missing for \(record.attemptID)")
        }
        let actualFiles: [String: String]
        do {
            actualFiles = try hashTree(preservedPath)
        } catch {
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: try captureIfPresent(record.stagedRelativePath),
                liveSHA256: nil
            )
        }
        let preservedIdentity = try identityOf(preservedPath)
        let matches = actualFiles == record.expectedFiles
            && preservedIdentity.inode == record.expectedInode
            && preservedIdentity.device == record.expectedDevice
        let stagedComplete = try stagingTreeIsComplete(record)
        if !matches || stagedComplete == false {
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: try captureIfPresent(record.stagedRelativePath),
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        }
        if try existsNoValidate(record.relativePath) {
            let live = try identityOf(record.relativePath)
            if live.device == record.stagedDevice && live.inode == record.stagedInode {
                record.phase = .replaced
                record.publishedDevice = live.device
                record.publishedInode = live.inode
                try saveJournal(record)
                return nil
            }
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: try captureIfPresent(record.stagedRelativePath),
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        }
        guard let stagedTree = record.stagedRelativePath else {
            return .recoveryRequired(message: "missing staged directory")
        }
        do {
            try renameExclusive(from: stagedTree, to: record.relativePath)
        } catch let error as FileBackendError where error.code == .externalWriteConflict {
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(preservedPath),
                staged: try captureIfPresent(stagedTree),
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        }
        let published = try identityOf(record.relativePath)
        record.phase = .replaced
        record.publishedDevice = published.device
        record.publishedInode = published.inode
        try saveJournal(record)
        return nil
    }

    private func finishReplaced(_ record: inout JournalRecord, directory: Bool) throws -> MutationResult {
        guard try existsNoValidate(record.relativePath) else {
            record.phase = .conflict
            try saveJournal(record)
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(record.preservedRelativePath),
                staged: try captureIfPresent(record.stagedRelativePath ?? record.publishRelativePath),
                liveSHA256: nil
            )
        }
        let live = try identityOf(record.relativePath)
        let inodeOK = live.device == record.publishedDevice && live.inode == record.publishedInode
        let contentOK: Bool
        if directory {
            contentOK = (try? hashTree(record.relativePath)) == record.replacementFiles
        } else {
            contentOK = (try? hashFile(record.relativePath)) == record.newSHA256
        }
        let preservedOK: Bool
        if let preservedPath = record.preservedRelativePath, try existsNoValidate(preservedPath) {
            if directory {
                preservedOK = (try? hashTree(preservedPath)) == record.expectedFiles
            } else {
                preservedOK = (try? hashFile(preservedPath)) == record.expectedSHA256
            }
        } else {
            preservedOK = false
        }
        if inodeOK && contentOK && preservedOK {
            record.phase = .committed
            try saveJournal(record)
            let targetHash = directory
                ? manifestDigest(record.replacementFiles ?? [:])
                : (record.newSHA256 ?? "")
            return .committed(
                targetSHA256: targetHash,
                preserved: try captureIfPresent(record.preservedRelativePath)
            )
        }
        // Leave the live object alone. A third write may already be there.
        record.phase = .conflict
        try saveJournal(record)
        let stagedPath = directory ? record.stagedRelativePath : (record.stagedRelativePath ?? record.publishRelativePath)
        return .conflict(
            code: .externalWriteConflict,
            preserved: try captureIfPresent(record.preservedRelativePath),
            staged: try captureIfPresent(stagedPath),
            liveSHA256: try liveHashIfFile(record.relativePath)
        )
    }

    private func stagingTreeIsComplete(_ record: JournalRecord) throws -> Bool {
        guard let staged = record.stagedRelativePath, try existsNoValidate(staged) else {
            return false
        }
        let actual = try hashTree(staged)
        return actual == record.replacementFiles
    }

    private func stopIfNeeded(_ record: JournalRecord, stopAfter: JournalPhase) throws -> MutationResult? {
        if stopAfter != .committed && record.phase.rank >= stopAfter.rank {
            return try park(record)
        }
        return nil
    }

    private func conflictNow(_ record: JournalRecord) throws -> MutationResult {
        .conflict(
            code: .externalWriteConflict,
            preserved: try captureIfPresent(record.preservedRelativePath),
            staged: try captureIfPresent(record.stagedRelativePath),
            liveSHA256: try liveHashIfFile(record.relativePath)
        )
    }

    private func park(_ record: JournalRecord) throws -> MutationResult {
        .stopped(
            phase: record.phase,
            preserved: try captureIfPresent(record.preservedRelativePath),
            staged: try captureIfPresent(record.stagedRelativePath)
        )
    }
}
