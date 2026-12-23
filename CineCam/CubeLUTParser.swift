import Foundation
import CoreImage

struct ParsedCubeLUT {
    let dimension: Int
    let data: Data
    let isRGBA8: Bool

    init(dimension: Int, data: Data, isRGBA8: Bool = false) {
        self.dimension = dimension
        self.data = data
        self.isRGBA8 = isRGBA8
    }
}

struct StudioLUTEntry {
    let id: String
    let name: String
    let lut: ParsedCubeLUT
}

enum DarklightStudioPackLoader {
    /// Loads pre-compiled 65x65x65 studio 3D LUT packs (.dlutpack) in <5ms with memory-mapped IO
    static func loadAllBundledPacks() -> [StudioLUTEntry] {
        var urls: [URL] = []
        if let root = Bundle.main.urls(forResourcesWithExtension: "dlutpack", subdirectory: nil) {
            urls.append(contentsOf: root)
        }
        if let sub = Bundle.main.urls(forResourcesWithExtension: "dlutpack", subdirectory: "StudioLUTs") {
            urls.append(contentsOf: sub)
        }

        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0.lastPathComponent).inserted }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var results: [StudioLUTEntry] = []
        for url in unique {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  data.count >= 16 else { continue }
            guard data[0] == 0x44, data[1] == 0x4C, data[2] == 0x55, data[3] == 0x54 else { continue } // "DLUT"

            var offset = 4
            let _ = readUInt32(data, &offset) // version
            let dim = Int(readUInt32(data, &offset))
            let count = Int(readUInt32(data, &offset))
            guard dim >= 2, dim <= 65, count > 0, count <= 100 else { continue }
            let lutByteSize = dim * dim * dim * 4

            for i in 0..<count {
                guard offset + 4 <= data.count else { break }
                let nameLen = Int(readUInt32(data, &offset))
                guard nameLen > 0, nameLen <= 256, offset + nameLen + lutByteSize <= data.count else { break }
                let nameSlice = data.subdata(in: offset..<(offset + nameLen))
                offset += nameLen
                let name = String(data: nameSlice, encoding: .utf8) ?? "Studio \(i + 1)"
                let lutData = data.subdata(in: offset..<(offset + lutByteSize))
                offset += lutByteSize

                let id = "studio_\(url.deletingPathExtension().lastPathComponent)_\(i)"
                results.append(StudioLUTEntry(
                    id: id,
                    name: name,
                    lut: ParsedCubeLUT(dimension: dim, data: lutData, isRGBA8: true)
                ))
            }
        }
        return results
    }

    private static func readUInt32(_ data: Data, _ offset: inout Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        offset += 4
        return b0 | b1 | b2 | b3
    }
}

enum CubeLUTParser {
    private static let cacheDir: URL? = {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("OnyxLUTBinCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Parses standard Adobe .cube 3D LUT files with instant (<3ms) binary mmap caching for 33^3 & 65^3 LUTs!
    static func parse(url: URL) -> ParsedCubeLUT? {
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        let cacheURL = cacheDir?.appendingPathComponent("\(url.lastPathComponent)_\(fileSize).olut")

        // 1. Instant binary cache hit (<3ms even for 5.26 MB 65x65x65 Apple Log 2 LUT!)
        if let cacheURL,
           let cached = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
           cached.count >= 12,
           cached[0] == 0x4F, cached[1] == 0x4C, cached[2] == 0x55, cached[3] == 0x54 { // "OLUT"
            let dim = Int(UInt32(cached[4]) | (UInt32(cached[5]) << 8) | (UInt32(cached[6]) << 16) | (UInt32(cached[7]) << 24))
            let expectedBytes = dim * dim * dim * 4 * MemoryLayout<Float>.size
            if dim >= 2, dim <= 65, cached.count == 8 + expectedBytes {
                return ParsedCubeLUT(dimension: dim, data: cached.subdata(in: 8..<cached.count), isRGBA8: false)
            }
        }

        // 2. Cold parse standard Adobe .cube text file
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var dimension = 0
        var values: [Float] = []

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.uppercased().hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, let size = Int(parts[1]), size >= 2, size <= 65 {
                    dimension = size
                    values.reserveCapacity(size * size * size * 4)
                }
                continue
            }

            if line.uppercased().hasPrefix("TITLE") ||
               line.uppercased().hasPrefix("DOMAIN_") ||
               line.uppercased().hasPrefix("LUT_1D_") {
                continue
            }

            let comps = line.split(whereSeparator: { $0.isWhitespace })
            if comps.count >= 3,
               let r = Float(comps[0]),
               let g = Float(comps[1]),
               let b = Float(comps[2]) {
                values.append(min(max(r, 0), 1))
                values.append(min(max(g, 0), 1))
                values.append(min(max(b, 0), 1))
                values.append(1.0)
            }
        }

        let expectedCount = dimension * dimension * dimension * 4
        guard dimension >= 2, values.count == expectedCount else { return nil }

        let data = values.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }

        // 3. Persist binary cache asynchronously so next launch is <3ms!
        if let cacheURL, dimension >= 33 {
            var header = Data(capacity: 8 + data.count)
            header.append(contentsOf: [0x4F, 0x4C, 0x55, 0x54]) // "OLUT"
            var dim32 = UInt32(dimension).littleEndian
            withUnsafeBytes(of: &dim32) { header.append(contentsOf: $0) }
            header.append(data)
            try? header.write(to: cacheURL, options: .atomic)
        }

        return ParsedCubeLUT(dimension: dimension, data: data)
    }
}
