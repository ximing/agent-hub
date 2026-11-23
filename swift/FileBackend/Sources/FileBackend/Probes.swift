import Darwin
import Foundation

extension AnchoredRoot {
    func runProbes() throws -> FileBackendCapabilities {
        var notes: [String] = []
        let flags = POSIX.currentFlags()
        notes.append(
            "O_EXCL=\(flags.oExcl) O_NOFOLLOW=\(flags.oNofollow) O_DIRECTORY=\(flags.oDirectory) O_CLOEXEC=\(flags.oCloexec) O_CREAT=\(flags.oCreat) O_NOFOLLOW_ANY=\(flags.oNofollowAny) F_FULLFSYNC=\(flags.fFullfsync) F_GETPATH=\(flags.fGetpath) RENAME_EXCL=\(flags.renameExcl) RENAME_SWAP=\(flags.renameSwap) RENAME_NOFOLLOW_ANY=\(flags.renameNofollowAny) AT_SYMLINK_NOFOLLOW=\(flags.atSymlinkNofollow)"
        )
        var swap = false
        var excl = false
        do {
            let caps = try POSIX.volumeCaps(canonicalPath: canonicalPath)
            swap = caps.swap
            excl = caps.excl
            notes.append("fstype=\(volume.fstype) fsid=\(volume.fsidA),\(volume.fsidB) VOL_CAP_INT_RENAME_SWAP=\(swap) VOL_CAP_INT_RENAME_EXCL=\(excl)")
        } catch {
            notes.append("getattrlist FAIL \(error)")
        }

        let exclusiveCreate = probeResult("exclusive-create", notes: &notes, probeExclusiveCreate)
        let capture = probeResult("capture-rename", notes: &notes, probeCaptureRename)
        let publish = probeResult("linkat-excl", notes: &notes, probeLinkExclusive)
        let dirPublish = probeResult("dir-rename-excl", notes: &notes, probeDirectoryExclusive)
        let nofollow = probeResult("nofollow", notes: &notes, probeNofollow)
        let journal = probeResult("journal", notes: &notes, probeJournal)
        let conflict = probeResult("conflict-self-test", notes: &notes, probeConflictKeepsBoth)

        // Empirical syscall probes decide the gate. Volume capability bits are evidence, not a substitute.
        let would = exclusiveCreate && capture && publish && dirPublish && nofollow && journal && conflict
        if !would {
            notes.append("enableAutomaticReplace=false")
        }
        return FileBackendCapabilities(
            filesystemType: volume.fstype,
            volumeSupportsRenameExcl: excl,
            volumeSupportsRenameSwap: swap,
            exclusiveCreateVerified: exclusiveCreate,
            captureRenameVerified: capture,
            exclusivePublishVerified: publish,
            directoryExclusiveRenameVerified: dirPublish,
            nofollowVerified: nofollow,
            journalVerified: journal,
            conflictSelfTestVerified: conflict,
            probeWouldEnableAutomaticReplace: would,
            enableAutomaticReplace: would,
            enableExclusiveCreate: exclusiveCreate && nofollow,
            runtimeFlags: flags,
            probeNotes: notes,
            filePublishPrimitive: publish ? "linkat (separate retained inode)" : "",
            directoryPublishPrimitive: dirPublish ? "renameatx_np(RENAME_EXCL)" : "",
            capturePrimitive: capture ? "renameat" : ""
        )
    }

    private func probeResult(_ name: String, notes: inout [String], _ body: () throws -> Bool) -> Bool {
        do {
            let ok = try body()
            notes.append("\(name)=\(ok ? "pass" : "FAIL")")
            return ok
        } catch {
            notes.append("\(name)=FAIL \(error)")
            return false
        }
    }

    private func probeExclusiveCreate() throws -> Bool {
        let name = probeName("excl")
        defer { try? discardProbe(name) }
        _ = try writeExclusive(relativePath: name, bytes: Data("p1".utf8), mode: 0o600)
        do {
            _ = try writeExclusive(relativePath: name, bytes: Data("p2".utf8), mode: 0o600)
            return false
        } catch let error as FileBackendError where error.code == .alreadyExists {
            return try read(relativePath: name) == Data("p1".utf8)
        }
    }

    private func probeCaptureRename() throws -> Bool {
        let name = probeName("cap")
        let id = UUID().uuidString
        let destDir = ".filebackend/recovery/probe-\(id)"
        let dest = destDir + "/preserved"
        defer {
            try? discardProbe(name)
            try? removeManaged(destDir)
        }
        let created = try writeExclusive(relativePath: name, bytes: Data("old".utf8), mode: 0o600)
        try mkdirManaged(destDir)
        try moveReplacingNothing(from: name, to: dest)
        let saved = try identityOf(dest)
        let bytes = try read(relativePath: dest)
        let stillThere = try exists(relativePath: name)
        return saved.inode == created.inode && saved.device == created.device && bytes == Data("old".utf8)
            && stillThere == false
    }

    private func probeLinkExclusive() throws -> Bool {
        let keep = probeName("keep")
        let fresh = probeName("fresh")
        let source = probeName("src")
        defer {
            try? discardProbe(keep)
            try? discardProbe(fresh)
            try? discardProbe(source)
        }
        _ = try writeExclusive(relativePath: keep, bytes: Data("KEEP".utf8), mode: 0o600)
        let sourceIdentity = try writeExclusive(relativePath: source, bytes: Data("NEW".utf8), mode: 0o600)
        do {
            try linkExclusive(from: source, to: keep)
            return false
        } catch let error as FileBackendError where error.code == .externalWriteConflict {
            if try read(relativePath: keep) != Data("KEEP".utf8) {
                return false
            }
        }
        try linkExclusive(from: source, to: fresh)
        let linked = try identityOf(fresh)
        let linkedBytes = try read(relativePath: fresh)
        return linked.inode == sourceIdentity.inode && linkedBytes == Data("NEW".utf8)
    }

    private func probeDirectoryExclusive() throws -> Bool {
        let existing = probeName("dstdir")
        let source = probeName("srcdir")
        let fresh = probeName("newdir")
        defer {
            try? discardProbe(existing)
            try? discardProbe(source)
            try? discardProbe(fresh)
        }
        try mkdirAt(existing, mode: 0o700)
        _ = try writeExclusive(relativePath: existing + "/keep.txt", bytes: Data("K".utf8), mode: 0o600)
        try mkdirAt(source, mode: 0o700)
        do {
            try renameExclusive(from: source, to: existing)
            return false
        } catch let error as FileBackendError where error.code == .externalWriteConflict {
            if try read(relativePath: existing + "/keep.txt") != Data("K".utf8) {
                return false
            }
        }
        try mkdirAt(source, mode: 0o700)
        try renameExclusive(from: source, to: fresh)
        return try identityOf(fresh).kind == .directory && (try exists(relativePath: source)) == false
    }

    private func probeNofollow() throws -> Bool {
        let real = probeName("realdir")
        let link = probeName("dirlink")
        defer {
            try? discardProbe(link)
            try? discardProbe(real)
        }
        try mkdirAt(real, mode: 0o700)
        let rc = link.withCString { linkName in
            real.withCString { target in
                symlinkat(target, rootFD, linkName)
            }
        }
        try POSIX.check(rc, "symlinkat")
        do {
            _ = try writeExclusive(relativePath: link + "/escaped.txt", bytes: Data("LEAK".utf8), mode: 0o600)
            return false
        } catch let error as FileBackendError where error.code == .preconditionFailed || error.code == .rootIdentityChanged {
            return try exists(relativePath: real + "/escaped.txt") == false
        }
    }

    private func probeJournal() throws -> Bool {
        let id = "probe-" + UUID().uuidString
        defer { try? removeManaged(".filebackend/journal/\(id).json") }
        let record = JournalRecord(
            schemaVersion: 1,
            attemptID: id,
            operation: .replaceFile,
            phase: .staged,
            relativePath: "probe-unused",
            expectedSHA256: "abc",
            expectedDevice: 1,
            expectedInode: 2,
            expectedMode: 0o600,
            expectedFiles: nil,
            newSHA256: "def",
            replacementFiles: nil,
            stagedRelativePath: nil,
            publishRelativePath: nil,
            preservedRelativePath: nil,
            stagedDevice: nil,
            stagedInode: nil,
            publishedDevice: nil,
            publishedInode: nil,
            probe: true,
            preimageReaped: false,
            updatedAt: POSIX.nowString()
        )
        try saveJournal(record)
        let loaded = try loadJournal(id)
        return loaded.attemptID == id && loaded.phase == .staged && loaded.expectedSHA256 == "abc"
    }

    private func probeConflictKeepsBoth() throws -> Bool {
        let name = probeName("selftest")
        defer { try? discardProbe(name) }
        let original = Data("probe-A".utf8)
        let product = Data("probe-N".utf8)
        let edited = Data("probe-B".utf8)
        let created = try writeExclusive(relativePath: name, bytes: original, mode: 0o600)
        let attempt = try stageReplaceInternal(
            relativePath: name,
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created),
            probe: true
        )
        defer {
            if let record = try? loadJournal(attempt.id) {
                let paths = attemptPaths(id: attempt.id, operation: .replaceFile)
                try? removeManaged(".filebackend/journal/\(attempt.id).json")
                try? removeManaged(paths.stagingDir)
                try? removeManaged(paths.recoveryDir)
                _ = record
            }
        }
        try overwrite(name, edited)
        let result = try advance(attemptID: attempt.id, stopAfter: .committed, honorDisable: false)
        guard case .conflict(let code, let preserved, let staged, _) = result,
              code == .externalWriteConflict,
              let preserved,
              let staged
        else {
            return false
        }
        let preservedBytes = try read(relativePath: preserved.relativePath)
        let stagedBytes = try read(relativePath: staged.relativePath)
        let targetGone = try exists(relativePath: name) == false
        return preservedBytes == edited && stagedBytes == product && targetGone
            && preserved.identity.inode == created.inode
    }

    private func overwrite(_ relativePath: String, _ bytes: Data) throws {
        let (dir, name) = try openParent(relativePath)
        let fd = name.withCString {
            openat(dir.fd, $0, O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC)
        }
        try POSIX.check(fd, "overwrite \(relativePath)")
        defer { close(fd) }
        var offset = 0
        let raw = [UInt8](bytes)
        try raw.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while offset < raw.count {
                let count = write(fd, base.advanced(by: offset), raw.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIX.io("overwrite")
                }
                offset += count
            }
        }
        try POSIX.fullFsync(fd)
    }

    private func probeName(_ suffix: String) -> String {
        "probe-\(suffix)-\(UUID().uuidString)"
    }

    private func discardProbe(_ relativePath: String) throws {
        let parts = try POSIX.splitRelative(relativePath)
        guard let first = parts.first, first.hasPrefix("probe-") else {
            throw FileBackendError(code: .preconditionFailed, message: "not a probe path")
        }
        if try existsNoValidate(relativePath) {
            try unlinkTree(relativePath)
        }
    }
}
