import TOMLDecoder

/// Syntax and semantics only. The library does not locate or write source spans.
enum TomlSyntaxValidating {
    static func snapshot(text: String, slot: Int) throws -> PresetSnapshot {
        guard (0...9).contains(slot) else { throw PresetEditError.invalidSlot }
        let root: TOMLTable
        do {
            root = try TOMLTable(source: text)
            // Construction validates structure; leaf values are lazy. This
            // official conversion validates every leaf, including unmanaged
            // nested arrays/inline tables. Never serialize the result.
            let _: [String: Any] = try Dictionary(root)
        } catch {
            throw PresetEditError.invalidSyntax
        }
        var target = root
        for key in ["tui", "presets", String(slot)] {
            guard target.contains(key: key) else {
                return PresetSnapshot(input: nil, label: nil, inputPresent: false, labelPresent: false, tableExisted: false)
            }
            do {
                target = try target.table(forKey: key)
            } catch {
                throw PresetEditError.unsupportedSyntax
            }
        }
        do {
            return PresetSnapshot(
                input: target.contains(key: "input") ? try target.string(forKey: "input") : nil,
                label: target.contains(key: "label") ? try target.string(forKey: "label") : nil,
                inputPresent: target.contains(key: "input"),
                labelPresent: target.contains(key: "label"),
                tableExisted: true
            )
        } catch {
            throw PresetEditError.unquoted
        }
    }
}
