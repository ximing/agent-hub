import Darwin
import FileBackend
import Foundation
import XCTest

final class FilePrimitiveTests: XCTestCase {
    func testRuntimeFlagsAndAPFSProbe() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let flags = root.capabilities.runtimeFlags
        XCTAssertEqual(flags.oExcl, 0x800)
        XCTAssertEqual(flags.oNofollow, 0x100)
        XCTAssertEqual(flags.oDirectory, 0x10_0000)
        XCTAssertEqual(flags.oCloexec, 0x100_0000)
        XCTAssertEqual(flags.oCreat, 0x200)
        XCTAssertEqual(flags.oNofollowAny, 0x2000_0000)
        XCTAssertEqual(flags.fFullfsync, 51)
        XCTAssertEqual(flags.fGetpath, 50)
        XCTAssertEqual(flags.renameExcl, 4)
        XCTAssertEqual(flags.renameSwap, 2)
        XCTAssertEqual(flags.renameNofollowAny, 16)
        XCTAssertEqual(flags.atSymlinkNofollow, 32)
        XCTAssertEqual(root.volume.fstype, "apfs")
        XCTAssertTrue(
            root.capabilities.probeWouldEnableAutomaticReplace,
            root.capabilities.probeNotes.joined(separator: "\n")
        )
        XCTAssertTrue(root.capabilities.enableAutomaticReplace)
        XCTAssertEqual(root.capabilities.capturePrimitive, "renameat")
        XCTAssertEqual(root.capabilities.filePublishPrimitive, "linkat (separate retained inode)")
        XCTAssertEqual(root.capabilities.directoryPublishPrimitive, "renameatx_np(RENAME_EXCL)")
        print("FILEBACKEND_EVIDENCE " + root.capabilities.probeNotes.joined(separator: " | "))
    }

    func testSuccessfulReplacePreservesOldInode() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("VERSION-A-ONLY".utf8)
        let product = Data("VERSION-N-ONLY".utf8)
        let created = try root.createFile(relativePath: "live.txt", bytes: original)
        let attempt = try root.stageReplace(
            relativePath: "live.txt",
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        let result = try root.commitReplace(attempt.id)
        guard case .committed(let targetSHA, let preserved) = result else {
            return XCTFail("expected commit, got \(result)")
        }
        XCTAssertEqual(targetSHA, FileDigest.sha256(product))
        XCTAssertEqual(try root.read(relativePath: "live.txt"), product)
        let saved = try XCTUnwrap(preserved)
        XCTAssertEqual(try root.read(relativePath: saved.relativePath), original)
        XCTAssertEqual(saved.identity.inode, created.inode)
        XCTAssertNotEqual(try root.fileIdentity(relativePath: "live.txt").inode, created.inode)
        XCTAssertTrue(saved.relativePath.hasPrefix(".filebackend/"))
        XCTAssertEqual(try root.phase(of: attempt.id), .committed)
    }

    func testExternalModifyAfterHashCheckKeepsBothVersions() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("VERSION-A-ONLY".utf8)
        let product = Data("VERSION-N-ONLY".utf8)
        let edited = Data("VERSION-B-ONLY".utf8)
        let created = try root.createFile(relativePath: "live.txt", bytes: original)
        let attempt = try root.stageReplace(
            relativePath: "live.txt",
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        XCTAssertEqual(try root.phase(of: attempt.id), .staged)
        try overwrite(fixture.root.appendingPathComponent("live.txt"), edited)
        let result = try root.commitReplace(attempt.id)
        guard case .conflict(let code, let preserved, let staged, _) = result else {
            return XCTFail("expected conflict, got \(result)")
        }
        XCTAssertEqual(code, .externalWriteConflict)
        let saved = try XCTUnwrap(preserved)
        let stagedObject = try XCTUnwrap(staged)
        XCTAssertEqual(try root.read(relativePath: saved.relativePath), edited)
        XCTAssertEqual(saved.identity.inode, created.inode)
        XCTAssertEqual(try root.read(relativePath: stagedObject.relativePath), product)
        XCTAssertNotEqual(saved.identity.inode, stagedObject.identity.inode)
        XCTAssertFalse(try root.exists(relativePath: "live.txt"))
        XCTAssertNotEqual(try root.phase(of: attempt.id), .committed)
        XCTAssertEqual(try root.read(relativePath: saved.relativePath), edited)
    }

    func testParentSymlinkDoesNotWriteOutsideOrIntoOldRoot() throws {
        let fixture = try Fixture()
        let outsideRoot = fixture.base.appendingPathComponent("outside/root", isDirectory: true)
        let parent = fixture.base.appendingPathComponent("tree/parent", isDirectory: true)
        let authorized = parent.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: authorized, withIntermediateDirectories: true)
        let anchor = try AnchoredRoot.open(url: authorized)
        let probe = Data("PROBE-OUTSIDE-9f3c1a7e".utf8)
        let parentReal = fixture.base.appendingPathComponent("tree/parent.real")
        XCTAssertEqual(rename(parent.path, parentReal.path), 0)
        XCTAssertEqual(symlink(fixture.base.appendingPathComponent("outside").path, parent.path), 0)
        XCTAssertThrowsError(try anchor.createFile(relativePath: "probe.txt", bytes: probe)) { error in
            XCTAssertEqual((error as? FileBackendError)?.code, .rootIdentityChanged)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideRoot.appendingPathComponent("probe.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parentReal.appendingPathComponent("root/probe.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.appendingPathComponent("root/probe.txt").path))
        if let enumerator = FileManager.default.enumerator(
            at: fixture.base.appendingPathComponent("outside"),
            includingPropertiesForKeys: nil
        ) {
            for case let url as URL in enumerator {
                guard url.hasDirectoryPath == false else { continue }
                let data = try Data(contentsOf: url)
                XCTAssertNil(data.range(of: probe), url.path)
            }
        }
    }

    func testExclusiveCreateDoesNotOverwrite() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        for iteration in 0..<40 {
            let name = "race-\(iteration).txt"
            let first = Data("AAAA-\(iteration)".utf8)
            let second = Data("BBBB-\(iteration)".utf8)
            let gate = DispatchGroup()
            gate.enter()
            gate.enter()
            let start = DispatchGroup()
            start.enter()
            start.enter()
            let results = LockedResults()
            DispatchQueue.global().async {
                start.leave()
                gate.wait()
                results.append(Result { try root.createFile(relativePath: name, bytes: first) })
            }
            DispatchQueue.global().async {
                start.leave()
                gate.wait()
                results.append(Result { try root.createFile(relativePath: name, bytes: second) })
            }
            start.wait()
            gate.leave()
            gate.leave()
            results.waitUntil(count: 2)
            let bytes = try root.read(relativePath: name)
            XCTAssertTrue(bytes == first || bytes == second, "mixed bytes \(bytes)")
            let failures = results.values.compactMap { $0.failure }
            XCTAssertEqual(failures.count, 1)
            XCTAssertEqual((failures[0] as? FileBackendError)?.code, .alreadyExists)
        }
    }

    func testExclusiveCreateTwoProcesses() throws {
        let helper = try helperBinary()
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        _ = root
        for iteration in 0..<6 {
            let name = "proc-\(iteration).txt"
            let go = fixture.base.appendingPathComponent("go-\(iteration)").path
            let payloads = ["LEFT-\(iteration)", "RIGHT-\(iteration)"]
            var processes: [Process] = []
            var results: [String] = []
            for (index, text) in payloads.enumerated() {
                let arrived = fixture.base.appendingPathComponent("arrived-\(iteration)-\(index)").path
                let result = fixture.base.appendingPathComponent("result-\(iteration)-\(index)").path
                results.append(result)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: helper)
                process.arguments = [
                    "create",
                    "--root=\(fixture.root.path)",
                    "--relative=\(name)",
                    "--text=\(text)",
                    "--arrived=\(arrived)",
                    "--go=\(go)",
                    "--result=\(result)",
                ]
                try process.run()
                processes.append(process)
            }
            let deadline = Date().addingTimeInterval(40)
            for index in 0..<2 {
                let arrived = fixture.base.appendingPathComponent("arrived-\(iteration)-\(index)").path
                while !FileManager.default.fileExists(atPath: arrived) && Date() < deadline {
                    usleep(20_000)
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: arrived))
            }
            _ = FileManager.default.createFile(atPath: go, contents: Data("go".utf8))
            for process in processes {
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0)
            }
            let opened = try AnchoredRoot.open(url: fixture.root)
            let bytes = try opened.read(relativePath: name)
            XCTAssertTrue(
                bytes == Data(payloads[0].utf8) || bytes == Data(payloads[1].utf8)
            )
            let statuses = try results.map { try String(contentsOfFile: $0, encoding: .utf8) }
            XCTAssertEqual(statuses.filter { $0.hasPrefix("OK") }.count, 1)
            XCTAssertEqual(statuses.filter { $0.contains("ALREADY_EXISTS") }.count, 1)
        }
    }

    func testDeleteCapturesModifiedBytesAndDoesNotUnlinkThem() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("DELETE-A".utf8)
        let edited = Data("DELETE-B-ACTUAL".utf8)
        let created = try root.createFile(relativePath: "gone.txt", bytes: original)
        let attempt = try root.stageDelete(
            relativePath: "gone.txt",
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        try overwrite(fixture.root.appendingPathComponent("gone.txt"), edited)
        let result = try root.commitDelete(attempt.id)
        guard case .conflict(let code, let preserved, _, let live) = result else {
            return XCTFail("expected conflict, got \(result)")
        }
        XCTAssertEqual(code, .externalWriteConflict)
        XCTAssertNil(live)
        let saved = try XCTUnwrap(preserved)
        XCTAssertEqual(saved.identity.inode, created.inode)
        XCTAssertGreaterThanOrEqual(saved.identity.linkCount, 1)
        XCTAssertEqual(try root.read(relativePath: saved.relativePath), edited)
        XCTAssertEqual(try root.read(relativePath: saved.relativePath), edited)
        XCTAssertFalse(try root.exists(relativePath: "gone.txt"))
        XCTAssertEqual(try root.phase(of: attempt.id), .conflict)

        let clean = Data("DELETE-CLEAN".utf8)
        let cleanIdentity = try root.createFile(relativePath: "clean.txt", bytes: clean)
        let parked = try root.stageDelete(
            relativePath: "clean.txt",
            expected: ExpectedFile(sha256: FileDigest.sha256(clean), identity: cleanIdentity)
        )
        let stopped = try root.commitDelete(parked.id, stopAfter: .preserved)
        guard case .stopped(let phase, let preservedClean, _) = stopped else {
            return XCTFail("expected preserved stop, got \(stopped)")
        }
        XCTAssertEqual(phase, .preserved)
        let third = Data("DELETE-C-THIRD".utf8)
        try writeNew(fixture.root.appendingPathComponent("clean.txt"), third)
        let restarted = try AnchoredRoot.open(url: fixture.root)
        _ = try restarted.recover()
        XCTAssertEqual(try restarted.read(relativePath: "clean.txt"), third)
        let kept = try XCTUnwrap(preservedClean)
        XCTAssertEqual(try restarted.read(relativePath: kept.relativePath), clean)
        XCTAssertNotEqual(try restarted.phase(of: parked.id), .committed)
    }

    func testOldHandleWritesPreservedInodeAfterCommit() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("v1".utf8)
        let product = Data("v2".utf8)
        let created = try root.createFile(relativePath: "live.txt", bytes: original)
        let fd = fixture.root.appendingPathComponent("live.txt").path.withCString {
            open($0, O_RDWR | O_CLOEXEC)
        }
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        let attempt = try root.stageReplace(
            relativePath: "live.txt",
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        let result = try root.commitReplace(attempt.id)
        guard case .committed(_, let preserved) = result else {
            return XCTFail("expected commit, got \(result)")
        }
        let extra = Array("+old".utf8)
        let wrote = extra.withUnsafeBytes { raw in
            pwrite(fd, raw.baseAddress, extra.count, off_t(original.count))
        }
        XCTAssertEqual(wrote, extra.count, "old fd write is not blocked; errno \(errno)")
        let saved = try XCTUnwrap(preserved)
        XCTAssertEqual(saved.identity.inode, created.inode)
        XCTAssertEqual(try root.read(relativePath: saved.relativePath), Data("v1+old".utf8))
        XCTAssertEqual(try root.read(relativePath: "live.txt"), product)
        XCTAssertNotEqual(try root.fileIdentity(relativePath: "live.txt").inode, created.inode)
        XCTAssertEqual(try root.phase(of: attempt.id), .committed)
    }

    func testInProcessRecoveryDoesNotClobberThirdVersion() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("VERSION-A-ONLY".utf8)
        let product = Data("VERSION-N-ONLY".utf8)
        let third = Data("VERSION-C-THIRD".utf8)
        let created = try root.createFile(relativePath: "live.txt", bytes: original)
        let attempt = try root.stageReplace(
            relativePath: "live.txt",
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        let stopped = try root.commitReplace(attempt.id, stopAfter: .replaced)
        guard case .stopped(let phase, let preserved, let staged) = stopped else {
            return XCTFail("expected replaced stop, got \(stopped)")
        }
        XCTAssertEqual(phase, .replaced)
        XCTAssertEqual(try root.read(relativePath: "live.txt"), product)
        try overwrite(fixture.root.appendingPathComponent("live.txt"), third)
        let restarted = try AnchoredRoot.open(url: fixture.root)
        _ = try restarted.recover()
        XCTAssertEqual(try restarted.read(relativePath: "live.txt"), third)
        let saved = try XCTUnwrap(preserved)
        let stagedObject = try XCTUnwrap(staged)
        XCTAssertEqual(try restarted.read(relativePath: saved.relativePath), original)
        XCTAssertEqual(try restarted.read(relativePath: stagedObject.relativePath), product)
        XCTAssertEqual(try restarted.phase(of: attempt.id), .conflict)
        XCTAssertNotEqual(try restarted.fileIdentity(relativePath: stagedObject.relativePath).inode,
                          try restarted.fileIdentity(relativePath: "live.txt").inode)
    }

    func testRecoveryCompletesCleanPreservedReplaceWithoutThirdWrite() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("VERSION-A-ONLY".utf8)
        let product = Data("VERSION-N-ONLY".utf8)
        let created = try root.createFile(relativePath: "live.txt", bytes: original)
        let attempt = try root.stageReplace(
            relativePath: "live.txt",
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        let stopped = try root.commitReplace(attempt.id, stopAfter: .preserved)
        guard case .stopped(let phase, _, _) = stopped else {
            return XCTFail("expected preserved stop, got \(stopped)")
        }
        XCTAssertEqual(phase, .preserved)
        XCTAssertFalse(try root.exists(relativePath: "live.txt"))
        let restarted = try AnchoredRoot.open(url: fixture.root)
        _ = try restarted.recover()
        XCTAssertEqual(try restarted.read(relativePath: "live.txt"), product)
        XCTAssertEqual(try restarted.phase(of: attempt.id), .committed)
        let record = try restarted.journal(of: attempt.id)
        let preservedPath = try XCTUnwrap(record.preservedRelativePath)
        XCTAssertEqual(try restarted.read(relativePath: preservedPath), original)
    }

    func testRecoveryFromPreservedDoesNotInstallOverThirdFile() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("VERSION-A-ONLY".utf8)
        let product = Data("VERSION-N-ONLY".utf8)
        let third = Data("VERSION-C-THIRD".utf8)
        let created = try root.createFile(relativePath: "live.txt", bytes: original)
        let attempt = try root.stageReplace(
            relativePath: "live.txt",
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        _ = try root.commitReplace(attempt.id, stopAfter: .preserved)
        try writeNew(fixture.root.appendingPathComponent("live.txt"), third)
        let restarted = try AnchoredRoot.open(url: fixture.root)
        _ = try restarted.recover()
        XCTAssertEqual(try restarted.read(relativePath: "live.txt"), third)
        let record = try restarted.journal(of: attempt.id)
        XCTAssertEqual(try restarted.read(relativePath: try XCTUnwrap(record.preservedRelativePath)), original)
        XCTAssertEqual(try restarted.read(relativePath: try XCTUnwrap(record.stagedRelativePath)), product)
        XCTAssertNotEqual(record.phase, .committed)
    }

    func testSigkillRecoveryDoesNotClobberThirdVersion() throws {
        let helper = try helperBinary()
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("VERSION-A-ONLY".utf8)
        let product = "VERSION-N-ONLY"
        let third = Data("VERSION-C-THIRD".utf8)
        let created = try root.createFile(relativePath: "live.txt", bytes: original)
        let ready = fixture.base.appendingPathComponent("ready.txt").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper)
        process.arguments = [
            "hold-preserved",
            "--root=\(fixture.root.path)",
            "--relative=live.txt",
            "--expected-sha=\(FileDigest.sha256(original))",
            "--expected-device=\(created.device)",
            "--expected-inode=\(created.inode)",
            "--new-text=\(product)",
            "--ready=\(ready)",
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        defer {
            if process.isRunning {
                kill(pid_t(process.processIdentifier), SIGKILL)
                process.waitUntilExit()
            }
        }
        let deadline = Date().addingTimeInterval(40)
        var readyText = ""
        while Date() < deadline && process.isRunning {
            readyText = (try? String(contentsOfFile: ready, encoding: .utf8)) ?? ""
            if readyText.hasPrefix("READY") || readyText.hasPrefix("FAIL") {
                break
            }
            usleep(20_000)
        }
        XCTAssertTrue(readyText.hasPrefix("READY"), "ready=\(readyText) running=\(process.isRunning)")
        let attemptID = readyText.replacingOccurrences(of: "READY ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        kill(pid_t(process.processIdentifier), SIGKILL)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        try writeNew(fixture.root.appendingPathComponent("live.txt"), third)
        let restarted = try AnchoredRoot.open(url: fixture.root)
        _ = try restarted.recover()
        XCTAssertEqual(try restarted.read(relativePath: "live.txt"), third)
        let record = try restarted.journal(of: attemptID)
        XCTAssertNotEqual(record.phase, .committed)
        XCTAssertEqual(try restarted.read(relativePath: try XCTUnwrap(record.preservedRelativePath)), original)
        XCTAssertEqual(try restarted.read(relativePath: try XCTUnwrap(record.stagedRelativePath)), Data(product.utf8))
    }

    func testDirectorySwitchInterruptDoesNotCommitPartialTree() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let originalA = Data("A1".utf8)
        let originalB = Data("B1".utf8)
        _ = try root.createFile(relativePath: "pkg/a.txt", bytes: originalA)
        _ = try root.createFile(relativePath: "pkg/b.txt", bytes: originalB)
        let expected = try root.snapshotDirectory(relativePath: "pkg")
        let partial = try root.stageDirectorySwitch(
            relativePath: "pkg",
            replacementFiles: ["a.txt": Data("A2".utf8), "b.txt": Data("B2".utf8)],
            expected: expected,
            stopAfterFilesWritten: 1
        )
        XCTAssertEqual(try root.phase(of: partial.id), .prepared)
        XCTAssertEqual(try root.read(relativePath: "pkg/a.txt"), originalA)
        XCTAssertEqual(try root.read(relativePath: "pkg/b.txt"), originalB)
        let aborted = try root.commitDirectorySwitch(partial.id)
        guard case .stopped(let abortedPhase, _, _) = aborted else {
            return XCTFail("expected abort, got \(aborted)")
        }
        XCTAssertEqual(abortedPhase, .aborted)
        XCTAssertNotEqual(abortedPhase, .committed)
        XCTAssertEqual(try root.read(relativePath: "pkg/a.txt"), originalA)
        XCTAssertEqual(try root.read(relativePath: "pkg/b.txt"), originalB)

        let full = try root.stageDirectorySwitch(
            relativePath: "pkg",
            replacementFiles: ["a.txt": Data("A2".utf8), "b.txt": Data("B2".utf8)],
            expected: expected
        )
        let parked = try root.commitDirectorySwitch(full.id, stopAfter: .preserved)
        guard case .stopped(let parkedPhase, let preserved, let staged) = parked else {
            return XCTFail("expected preserved directory, got \(parked)")
        }
        XCTAssertEqual(parkedPhase, .preserved)
        XCTAssertFalse(try root.exists(relativePath: "pkg"))
        let preservedDir = try XCTUnwrap(preserved)
        let stagedDir = try XCTUnwrap(staged)
        XCTAssertEqual(try root.read(relativePath: preservedDir.relativePath + "/a.txt"), originalA)
        XCTAssertEqual(try root.read(relativePath: preservedDir.relativePath + "/b.txt"), originalB)
        try FileManager.default.removeItem(at: childURL(fixture.root, stagedDir.relativePath + "/b.txt"))
        try FileManager.default.createDirectory(
            at: childURL(fixture.root, "pkg"),
            withIntermediateDirectories: true
        )
        let third = Data("C3".utf8)
        try writeNew(childURL(fixture.root, "pkg/c.txt"), third)
        let restarted = try AnchoredRoot.open(url: fixture.root)
        _ = try restarted.recover()
        XCTAssertEqual(try restarted.read(relativePath: "pkg/c.txt"), third)
        XCTAssertNotEqual(try restarted.phase(of: full.id), .committed)
        XCTAssertEqual(try restarted.read(relativePath: preservedDir.relativePath + "/a.txt"), originalA)
        XCTAssertEqual(try restarted.read(relativePath: preservedDir.relativePath + "/b.txt"), originalB)
        XCTAssertFalse(try restarted.exists(relativePath: "pkg/a.txt"))
    }

    func testDirectoryRecoveryPublishesOnlyCompleteTree() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        _ = try root.createFile(relativePath: "pkg/a.txt", bytes: Data("A1".utf8))
        _ = try root.createFile(relativePath: "pkg/b.txt", bytes: Data("B1".utf8))
        let expected = try root.snapshotDirectory(relativePath: "pkg")
        let attempt = try root.stageDirectorySwitch(
            relativePath: "pkg",
            replacementFiles: ["a.txt": Data("A2".utf8), "b.txt": Data("B2".utf8)],
            expected: expected
        )
        _ = try root.commitDirectorySwitch(attempt.id, stopAfter: .preserved)
        let restarted = try AnchoredRoot.open(url: fixture.root)
        _ = try restarted.recover()
        XCTAssertEqual(try restarted.phase(of: attempt.id), .committed)
        XCTAssertEqual(try restarted.read(relativePath: "pkg/a.txt"), Data("A2".utf8))
        XCTAssertEqual(try restarted.read(relativePath: "pkg/b.txt"), Data("B2".utf8))
        let record = try restarted.journal(of: attempt.id)
        let preserved = try XCTUnwrap(record.preservedRelativePath)
        XCTAssertEqual(try restarted.read(relativePath: preserved + "/a.txt"), Data("A1".utf8))
        XCTAssertEqual(try restarted.read(relativePath: preserved + "/b.txt"), Data("B1".utf8))
    }

    func testReapKeepsConflictMaterialAndDropsOnlyCommittedPreimage() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        let original = Data("REAP-A".utf8)
        let product = Data("REAP-N".utf8)
        let edited = Data("REAP-B".utf8)
        let created = try root.createFile(relativePath: "conflict.txt", bytes: original)
        let conflictAttempt = try root.stageReplace(
            relativePath: "conflict.txt",
            newBytes: product,
            expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
        )
        try overwrite(fixture.root.appendingPathComponent("conflict.txt"), edited)
        let conflict = try root.commitReplace(conflictAttempt.id)
        guard case .conflict(_, let preserved, let staged, _) = conflict else {
            return XCTFail("expected conflict \(conflict)")
        }
        let preservedPath = try XCTUnwrap(preserved).relativePath
        let stagedPath = try XCTUnwrap(staged).relativePath

        let goodOriginal = Data("GOOD-A".utf8)
        let goodProduct = Data("GOOD-N".utf8)
        let goodIdentity = try root.createFile(relativePath: "good.txt", bytes: goodOriginal)
        let goodAttempt = try root.stageReplace(
            relativePath: "good.txt",
            newBytes: goodProduct,
            expected: ExpectedFile(sha256: FileDigest.sha256(goodOriginal), identity: goodIdentity)
        )
        let committed = try root.commitReplace(goodAttempt.id)
        guard case .committed(_, let goodPreserved) = committed else {
            return XCTFail("expected commit \(committed)")
        }
        let goodPath = try XCTUnwrap(goodPreserved).relativePath
        let report = try root.reap(ttl: 0)
        XCTAssertTrue(report.retained.contains(preservedPath))
        XCTAssertFalse(report.removed.contains(preservedPath))
        XCTAssertEqual(try root.read(relativePath: preservedPath), edited)
        XCTAssertEqual(try root.read(relativePath: stagedPath), product)
        XCTAssertTrue(report.removed.contains(goodPath))
        XCTAssertFalse(try root.exists(relativePath: goodPath))
        XCTAssertEqual(try root.read(relativePath: "good.txt"), goodProduct)
    }

    func testDisabledReplaceDoesNotModifyTarget() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root, forceDisableAutomaticReplace: true)
        XCTAssertTrue(root.capabilities.probeWouldEnableAutomaticReplace)
        XCTAssertFalse(root.capabilities.enableAutomaticReplace)
        let original = Data("STAY".utf8)
        let created = try root.createFile(relativePath: "stay.txt", bytes: original)
        XCTAssertThrowsError(
            try root.stageReplace(
                relativePath: "stay.txt",
                newBytes: Data("NOPE".utf8),
                expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: created)
            )
        ) { error in
            XCTAssertEqual((error as? FileBackendError)?.code, .automaticReplaceDisabled)
        }
        XCTAssertThrowsError(try root.commitReplace("not-an-attempt")) { error in
            XCTAssertEqual((error as? FileBackendError)?.code, .automaticReplaceDisabled)
        }
        XCTAssertEqual(try root.read(relativePath: "stay.txt"), original)
        XCTAssertEqual(try root.fileIdentity(relativePath: "stay.txt").inode, created.inode)
    }

    func testSymlinkReplaceUnlinksTheLinkAndLeavesTheTarget() throws {
        let fixture = try Fixture()
        let root = try AnchoredRoot.open(url: fixture.root)
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("entity"), withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: fixture.root.appendingPathComponent("entity/SKILL.md"))
        let outside = fixture.base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("canary".utf8).write(to: outside.appendingPathComponent("SKILL.md"))
        let created = try root.createSymlink(relativePath: "entry", target: fixture.root.appendingPathComponent("entity").path)
        let node = try root.symlinkNode(relativePath: "entry")
        XCTAssertEqual(node.identity.inode, created.inode)
        XCTAssertEqual(node.target, fixture.root.appendingPathComponent("entity").path)
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent("entry/SKILL.md"), encoding: .utf8), "v1")
        let replaced = try root.replaceSymlink(relativePath: "entry", expected: created, target: outside.path)
        XCTAssertNotEqual(replaced.inode, created.inode)
        XCTAssertEqual(try root.symlinkNode(relativePath: "entry").target, outside.path)
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent("entity/SKILL.md"), encoding: .utf8), "v1")
        try root.unlinkSymlink(relativePath: "entry", expected: replaced)
        XCTAssertFalse(try root.exists(relativePath: "entry"))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("SKILL.md"), encoding: .utf8), "canary")
        XCTAssertThrowsError(try root.unlinkSymlink(relativePath: "entry", expected: replaced))
    }
}

private final class Fixture {
    let base: URL
    let root: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("filebackend-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.base = base
        self.root = root
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }
}

private func childURL(_ root: URL, _ relative: String) -> URL {
    relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
}

private func overwrite(_ url: URL, _ data: Data) throws {
    let fd = url.path.withCString { open($0, O_WRONLY | O_TRUNC | O_CLOEXEC) }
    if fd < 0 {
        throw POSIXError(.ENOENT)
    }
    defer { close(fd) }
    try writeFully(fd, data)
}

private func writeNew(_ url: URL, _ data: Data) throws {
    let fd = url.path.withCString { open($0, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode_t(0o644)) }
    if fd < 0 {
        throw POSIXError(.EEXIST)
    }
    defer { close(fd) }
    try writeFully(fd, data)
}

private func writeFully(_ fd: Int32, _ data: Data) throws {
    let raw = [UInt8](data)
    var offset = 0
    try raw.withUnsafeBytes { buffer in
        guard let base = buffer.baseAddress else { return }
        while offset < raw.count {
            let count = write(fd, base.advanced(by: offset), raw.count - offset)
            if count < 0 {
                throw POSIXError(.EIO)
            }
            offset += count
        }
    }
}

private final class LockedResults: @unchecked Sendable {
    private let lock = NSLock()
    private let group = DispatchGroup()
    private var storage: [Result<FileIdentity, Error>] = []

    init() {
        group.enter()
    }

    func append(_ result: Result<FileIdentity, Error>) {
        lock.lock()
        storage.append(result)
        if storage.count == 2 {
            group.leave()
        }
        lock.unlock()
    }

    func waitUntil(count: Int) {
        _ = count
        group.wait()
    }

    var values: [Result<FileIdentity, Error>] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private extension Result where Failure == Error {
    var failure: Error? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

private func helperBinary() throws -> String {
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    if let found = findExecutable(named: "filebackend-crash", under: packageRoot.appendingPathComponent(".build")) {
        return found
    }
    var executable = packageRoot
    for _ in 0..<8 {
        executable.deleteLastPathComponent()
        if let found = findExecutable(
            named: "filebackend-crash",
            under: executable.appendingPathComponent(".build")
        ) {
            return found
        }
    }
    throw NSError(domain: "FileBackendTests", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "filebackend-crash was not built. Run swift build --product filebackend-crash before swift test.",
    ])
}

private func findExecutable(named name: String, under root: URL) -> String? {
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
        return nil
    }
    for case let url as URL in enumerator {
        if url.lastPathComponent == name && FileManager.default.isExecutableFile(atPath: url.path) {
            return url.path
        }
    }
    return nil
}


