import Foundation

/// POSIX ustar writer matched to the server `encodeUstar` checks.
/// Names and link targets must fit in 100 bytes. The archive ends with two zero blocks.
public enum UstarArchive {
    public struct File: Sendable, Equatable {
        public var path: String
        public var bytes: Data
        public var executable: Bool

        public init(path: String, bytes: Data, executable: Bool = false) {
            self.path = path
            self.bytes = bytes
            self.executable = executable
        }
    }

    public enum ArchiveError: Error, Equatable {
        case empty
        case nameTooLong(String)
        case tooManyFiles
    }

    public static let maxFiles = 200
    private static let block = 512

    public static func encode(files: [File]) throws -> Data {
        guard !files.isEmpty else { throw ArchiveError.empty }
        guard files.count <= maxFiles else { throw ArchiveError.tooManyFiles }
        var output = Data()
        for file in files {
            let name = Data(file.path.utf8)
            guard !name.isEmpty, name.count <= 100 else { throw ArchiveError.nameTooLong(file.path) }
            var header = Data(count: block)
            header.replaceSubrange(0..<name.count, with: name)
            writeOctal(&header, 100, 8, file.executable ? 0o755 : 0o644)
            writeOctal(&header, 108, 8, 0)
            writeOctal(&header, 116, 8, 0)
            writeOctal(&header, 124, 12, file.bytes.count)
            writeOctal(&header, 136, 12, 0)
            for index in 148..<156 { header[index] = 0x20 }
            header[156] = UInt8(ascii: "0")
            header.replaceSubrange(257..<262, with: Data("ustar".utf8))
            header[263] = UInt8(ascii: "0")
            header[264] = UInt8(ascii: "0")
            let sum = header.reduce(0) { $0 + Int($1) }
            let octal = String(sum, radix: 8).leftPad("0", to: 6)
            let checksum = Data(octal.utf8)
            header.replaceSubrange(148..<154, with: checksum)
            header[154] = 0
            header[155] = 0x20
            output.append(header)
            if !file.bytes.isEmpty {
                output.append(file.bytes)
                let remainder = file.bytes.count % block
                if remainder != 0 {
                    output.append(Data(count: block - remainder))
                }
            }
        }
        output.append(Data(count: block * 2))
        return output
    }

    private static func writeOctal(_ header: inout Data, _ offset: Int, _ length: Int, _ value: Int) {
        let text = String(value, radix: 8).leftPad("0", to: length - 1)
        let bytes = Data(text.utf8)
        header.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        header[offset + length - 1] = 0
    }
}

private extension String {
    func leftPad(_ character: Character, to length: Int) -> String {
        guard count < length else { return self }
        return String(repeating: character, count: length - count) + self
    }
}
