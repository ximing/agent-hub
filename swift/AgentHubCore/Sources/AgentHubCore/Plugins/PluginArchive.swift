import Foundation

/// Archive members become bounded in-memory files, never extraction paths.
/// Links, devices, duplicate names and ambiguous file/directory trees fail closed.
enum PluginArchive {
    static func unwrapped(_ files: [String: PluginPackageFile]) throws -> [String: PluginPackageFile] {
        if files["provider.json"] != nil { return files }
        let prefixes = Set(files.keys.compactMap { $0.split(separator: "/").first.map(String.init) })
        guard prefixes.count == 1, let prefix = prefixes.first, files[prefix + "/provider.json"] != nil else { throw pluginFailure("INVALID_MANIFEST", "Archive must contain one plugin root with provider.json.") }
        return Dictionary(uniqueKeysWithValues: files.map { (String($0.key.dropFirst(prefix.count + 1)), $0.value) })
    }
    private static func path(_ raw: String, directory: Bool) throws -> String {
        var raw = raw
        if raw.hasPrefix("./") { raw.removeFirst(2) }
        if directory && raw.hasSuffix("/") { raw.removeLast() }
        if directory && (raw.isEmpty || raw == ".") { return "" }
        guard PluginManifestValidator.validRelative(raw), !raw.hasPrefix("-"), !raw.contains("*"), !raw.contains("?"), !raw.contains("["),
              !raw.split(separator: "/").contains(where: { [".git", ".filebackend"].contains($0) }) else { throw pluginFailure("UNSAFE_ARCHIVE", "Archive contains an unsafe member path.") }
        return raw
    }
    private static func insert(_ name: String, bytes: Data, executable: Bool, files: inout [String: PluginPackageFile], total: inout Int) throws {
        guard files[name] == nil, files.count < 500, bytes.count <= 2_097_152 else { throw pluginFailure("PACKAGE_LIMIT", "Archive contains duplicate files or exceeds file limits.") }
        total += bytes.count
        guard total <= 20_971_520 else { throw pluginFailure("PACKAGE_LIMIT", "Archive exceeds 20 MiB.") }
        files[name] = PluginPackageFile(bytes: bytes, executable: executable)
    }
    private static func validateTree(_ files: [String: PluginPackageFile]) throws {
        for name in files.keys {
            let parts = name.split(separator: "/")
            for count in 1..<parts.count where files[parts.prefix(count).joined(separator: "/")] != nil { throw pluginFailure("UNSAFE_ARCHIVE", "Archive uses a file as a directory.") }
        }
    }
    static func tar(_ data: Data) throws -> [String: PluginPackageFile] {
        var offset = 0, nodes = 0, total = 0, files: [String: PluginPackageFile] = [:], ended = false
        func text(_ bytes: Data.SubSequence) throws -> String {
            let value = bytes.prefix(while: { $0 != 0 })
            guard let result = String(data: value, encoding: .utf8) else { throw pluginFailure("INVALID_ARCHIVE", "Archive member name is not UTF-8.") }
            return result
        }
        func octal(_ bytes: Data.SubSequence) throws -> Int {
            let value = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
            guard let result = Int(value.isEmpty ? "0" : value, radix: 8), result >= 0 else { throw pluginFailure("INVALID_ARCHIVE", "Invalid tar numeric field.") }
            return result
        }
        while offset + 512 <= data.count {
            let header = data.subdata(in: offset..<(offset + 512))
            if header.allSatisfy({ $0 == 0 }) { ended = true; break }
            nodes += 1
            guard nodes <= 1000 else { throw pluginFailure("PACKAGE_LIMIT", "Archive has too many members.") }
            let expected = try octal(header[148..<156])
            let sum = header.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element)) }
            guard sum == expected else { throw pluginFailure("INVALID_ARCHIVE", "Invalid tar header checksum.") }
            let kind = header[156]
            guard [UInt8(0), UInt8(ascii: "0"), UInt8(ascii: "5")].contains(kind) else { throw pluginFailure("UNSAFE_ARCHIVE", "Archive links and special members are not supported.") }
            let directory = kind == UInt8(ascii: "5")
            let prefix = try text(header[345..<500]), name = try text(header[0..<100])
            let member = try path(prefix.isEmpty ? name : prefix + "/" + name, directory: directory)
            let size = try octal(header[124..<136]), mode = try octal(header[100..<108])
            guard size <= 2_097_152, offset + 512 + size <= data.count, !directory || size == 0 else { throw pluginFailure("PACKAGE_LIMIT", "Invalid tar member size.") }
            if !directory { try insert(member, bytes: data.subdata(in: (offset + 512)..<(offset + 512 + size)), executable: mode & 0o111 != 0, files: &files, total: &total) }
            offset += 512 + ((size + 511) / 512) * 512
        }
        guard ended, !files.isEmpty else { throw pluginFailure("INVALID_ARCHIVE", "Tar archive is truncated or empty.") }
        try validateTree(files); return files
    }
    static func zip(_ data: Data, archive: URL, directory: URL) async throws -> [String: PluginPackageFile] {
        func u16(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 2 <= data.count else { throw pluginFailure("INVALID_ARCHIVE", "Truncated ZIP archive.") }
            return Int(data[offset]) | Int(data[offset + 1]) << 8
        }
        func u32(_ offset: Int) throws -> Int { try u16(offset) | u16(offset + 2) << 16 }
        guard data.count >= 22 else { throw pluginFailure("INVALID_ARCHIVE", "Truncated ZIP archive.") }
        var end: Int?
        for offset in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) {
            if try u32(offset) == 0x06054b50, try offset + 22 + u16(offset + 20) == data.count { end = offset; break }
        }
        guard let end, try u16(end + 4) == 0, try u16(end + 6) == 0,
              try u16(end + 8) == u16(end + 10), try u16(end + 10) <= 1000 else { throw pluginFailure("INVALID_ARCHIVE", "Split or oversized ZIP archives are not supported.") }
        let count = try u16(end + 10), centralSize = try u32(end + 12), centralStart = try u32(end + 16)
        guard centralStart + centralSize == end else { throw pluginFailure("INVALID_ARCHIVE", "Invalid ZIP central directory.") }
        var offset = centralStart, total = 0, files: [String: PluginPackageFile] = [:], seen = Set<String>()
        for _ in 0..<count {
            guard try u32(offset) == 0x02014b50, try u16(offset + 8) & 1 == 0, try u16(offset + 34) == 0 else { throw pluginFailure("INVALID_ARCHIVE", "Encrypted or malformed ZIP member.") }
            let nameLength = try u16(offset + 28), extra = try u16(offset + 30), comment = try u16(offset + 32)
            guard offset + 46 + nameLength + extra + comment <= end,
                  let name = String(data: data.subdata(in: (offset + 46)..<(offset + 46 + nameLength)), encoding: .utf8) else { throw pluginFailure("INVALID_ARCHIVE", "Invalid ZIP member name.") }
            let attributes = try u32(offset + 38), mode = attributes >> 16, type = mode & 0o170000
            let isDirectory = name.hasSuffix("/")
            guard type == 0 || type == (isDirectory ? 0o040000 : 0o100000) else { throw pluginFailure("UNSAFE_ARCHIVE", "ZIP contains a symbolic link or special file.") }
            let member = try path(name, directory: isDirectory)
            guard seen.insert(member).inserted else { throw pluginFailure("UNSAFE_ARCHIVE", "ZIP contains duplicate members.") }
            let size = try u32(offset + 24)
            guard size <= 2_097_152 else { throw pluginFailure("PACKAGE_LIMIT", "ZIP member exceeds 2 MiB.") }
            if !isDirectory {
                let expanded = try await PluginProcess.execute(binary: URL(fileURLWithPath: "/usr/bin/unzip"),
                    arguments: ["-p", archive.path, name], directory: directory, environment: ["PATH": "/usr/bin:/bin"],
                    input: Data(), timeout: 30, stdoutLimit: 2_097_152)
                guard expanded.status == 0, expanded.stdout.count == size else { throw pluginFailure("INVALID_ARCHIVE", "ZIP member failed integrity verification.") }
                try insert(member, bytes: expanded.stdout, executable: mode & 0o111 != 0, files: &files, total: &total)
            }
            offset += 46 + nameLength + extra + comment
        }
        guard offset == end, !files.isEmpty else { throw pluginFailure("INVALID_ARCHIVE", "ZIP central directory is inconsistent.") }
        try validateTree(files); return files
    }
}
