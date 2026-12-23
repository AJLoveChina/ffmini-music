import AVFoundation
import CoreFoundation
import Foundation

struct ExtractedAudioMetadata: Sendable {
    let title: String?
    let artist: String?
    let album: String?
    let duration: TimeInterval
    let artworkData: Data?
}

/// Decodes raw ID3 tag bytes and repairs CJK mojibake (GB18030/GBK, Big5, Shift-JIS/CP932,
/// EUC-KR/CP949, and UTF-8 mislabeled as ISO-8859-1 or MacRoman).
enum CJKTextDecoder {
    private static let gb18030Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )
    private static let big5Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
        )
    )
    private static let shiftJISEncoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.DOSJapanese.rawValue)
        )
    )
    private static let eucKREncoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)
        )
    )

    private enum CJKEncodingCandidate: CaseIterable {
        case gb18030
        case big5
        case shiftJIS
        case eucKR

        var encoding: String.Encoding {
            switch self {
            case .gb18030: return CJKTextDecoder.gb18030Encoding
            case .big5: return CJKTextDecoder.big5Encoding
            case .shiftJIS: return CJKTextDecoder.shiftJISEncoding
            case .eucKR: return CJKTextDecoder.eucKREncoding
            }
        }
    }

    /// Repairs a string that was likely misdecoded as ISO-8859-1 or MacRoman from UTF-8 or a legacy CJK encoding.
    static func repairMojibakeIfNeeded(
        _ input: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return input }

        // Already pure ASCII or already contains readable CJK characters -> leave untouched.
        if isPureASCII(trimmed) || containsReadableCJK(trimmed) {
            return decodePercentEncodedUTF8IfNeeded(trimmed)
        }

        // Case 1: Losslessly reversible to ISO-8859-1 (all scalars <= U+00FF).
        if let latin1Data = trimmed.data(using: .isoLatin1) {
            if let decoded = decodeRawBytes(
                latin1Data,
                preferredLanguages: preferredLanguages,
                requireMojibakeHeuristic: true
            ), decoded != trimmed {
                return decoded
            }
            return trimmed
        }

        // Case 2: Reversibly decoded by CoreAudio/AVFoundation as MacOSRoman.
        if containsMacRomanMojibakeArtifacts(trimmed),
           let macData = trimmed.data(using: .macOSRoman) {
            if let decoded = decodeRawBytes(
                macData,
                preferredLanguages: preferredLanguages,
                requireMojibakeHeuristic: false
            ), decoded != trimmed, (containsReadableCJK(decoded) || isUTF8ValidNonASCII(macData)) {
                return decoded
            }
        }

        return decodePercentEncodedUTF8IfNeeded(trimmed)
    }

    /// Repairs a group of related metadata strings (e.g. title, artist, album from the same file)
    /// using a single consistent encoding choice when legacy CJK bytes are detected.
    static func repairConsistentGroup(
        _ values: [String?],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [String?] {
        let rawSamples: [Data] = values.compactMap { value in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !isPureASCII(trimmed),
                  !containsReadableCJK(trimmed),
                  let data = trimmed.data(using: .isoLatin1),
                  looksLikeLatin1Mojibake(data) else {
                return nil
            }
            return data
        }

        if !rawSamples.isEmpty,
           let sharedEncoding = bestEncodingForGroup(rawSamples, preferredLanguages: preferredLanguages) {
            return values.map { value in
                guard let value else { return nil }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                if !isPureASCII(trimmed),
                   !containsReadableCJK(trimmed),
                   let data = trimmed.data(using: .isoLatin1),
                   looksLikeLatin1Mojibake(data),
                   let decoded = decodeWithEncoding(data, encoding: sharedEncoding) {
                    return decoded.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                }
                return repairMojibakeIfNeeded(trimmed, preferredLanguages: preferredLanguages).nilIfEmpty
            }
        }

        return values.map { value in
            guard let value else { return nil }
            return repairMojibakeIfNeeded(value, preferredLanguages: preferredLanguages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
        }
    }

    /// Decodes raw bytes from an ID3v1 tag or an ID3v2 ISO-8859-1 (`0x00`) text frame.
    static func decodeRawBytes(
        _ rawData: Data,
        preferredLanguages: [String] = Locale.preferredLanguages,
        requireMojibakeHeuristic: Bool = false
    ) -> String? {
        let cleaned = stripTrailingNulls(rawData)
        guard !cleaned.isEmpty else { return nil }

        // Pure ASCII.
        if cleaned.allSatisfy({ $0 < 0x80 }) {
            return String(data: cleaned, encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
        }

        // Strict UTF-8 with multi-byte sequences is extremely unambiguous.
        if let utf8 = String(data: cleaned, encoding: .utf8),
           !utf8.unicodeScalars.contains(where: { $0.value == 0xFFFD }) {
            let trimmedUTF8 = utf8.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUTF8.isEmpty {
                return trimmedUTF8
            }
        }

        // Handle pure Windows-1252 punctuation inside Western text (e.g. smart quotes 0x91..0x94, dashes 0x96..0x97).
        if isLikelyWindows1252WesternText(cleaned),
           let cp1252 = String(data: cleaned, encoding: .windowsCP1252) {
            return cp1252.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }

        // When repairing already-decoded Latin-1 strings, protect legitimate Western European text (e.g. Café, Björk).
        if requireMojibakeHeuristic && !looksLikeLatin1Mojibake(cleaned) {
            return nil
        }

        if !requireMojibakeHeuristic && !looksLikeLatin1Mojibake(cleaned) {
            // Genuine Western Latin-1 / Windows-1252 tag (e.g. Café, Über, Señor).
            return (String(data: cleaned, encoding: .windowsCP1252)
                ?? String(data: cleaned, encoding: .isoLatin1))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
        }

        if let encoding = bestEncodingForGroup([cleaned], preferredLanguages: preferredLanguages),
           let decoded = decodeWithEncoding(cleaned, encoding: encoding) {
            return decoded.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }

        if requireMojibakeHeuristic {
            return nil
        }

        return (String(data: cleaned, encoding: .windowsCP1252)
            ?? String(data: cleaned, encoding: .isoLatin1))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    /// Decodes a group of raw byte buffers from the same file using one consistent encoding.
    static func decodeConsistentRawGroup(
        _ buffers: [Data?],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [String?] {
        let nonASCIIBuffers = buffers.compactMap { data -> Data? in
            guard let data else { return nil }
            let cleaned = stripTrailingNulls(data)
            guard !cleaned.isEmpty, cleaned.contains(where: { $0 >= 0x80 }) else { return nil }
            return cleaned
        }

        // If every non-ASCII buffer is valid UTF-8, decode all as UTF-8.
        if !nonASCIIBuffers.isEmpty,
           nonASCIIBuffers.allSatisfy({ isUTF8ValidNonASCII($0) }) {
            return buffers.map { data in
                guard let data else { return nil }
                let cleaned = stripTrailingNulls(data)
                return String(data: cleaned, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty
            }
        }

        let mojibakeBuffers = nonASCIIBuffers.filter {
            !isLikelyWindows1252WesternText($0) && looksLikeLatin1Mojibake($0)
        }

        if !mojibakeBuffers.isEmpty,
           let sharedEncoding = bestEncodingForGroup(mojibakeBuffers, preferredLanguages: preferredLanguages) {
            return buffers.map { data in
                guard let data else { return nil }
                let cleaned = stripTrailingNulls(data)
                guard !cleaned.isEmpty else { return nil }
                if cleaned.allSatisfy({ $0 < 0x80 }) {
                    return String(data: cleaned, encoding: .ascii)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .nilIfEmpty
                }
                if isUTF8ValidNonASCII(cleaned), let utf8 = String(data: cleaned, encoding: .utf8) {
                    return utf8.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                }
                if let decoded = decodeWithEncoding(cleaned, encoding: sharedEncoding) {
                    return decoded.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                }
                return decodeRawBytes(cleaned, preferredLanguages: preferredLanguages)
            }
        }

        return buffers.map { data in
            guard let data else { return nil }
            return decodeRawBytes(data, preferredLanguages: preferredLanguages)
        }
    }

    // MARK: - Scoring & Heuristics

    private static func bestEncodingForGroup(
        _ samples: [Data],
        preferredLanguages: [String]
    ) -> String.Encoding? {
        // 1. Check strict UTF-8 across all samples.
        if samples.allSatisfy({ isUTF8ValidNonASCII($0) }) {
            return .utf8
        }

        let orderedCandidates = candidateOrder(for: preferredLanguages)
        var bestEncoding: String.Encoding?
        var bestScore = Int.min

        for (priorityIndex, candidate) in orderedCandidates.enumerated() {
            var totalScore = 0
            var decodedCount = 0
            var cjkCharCount = 0

            for sample in samples {
                guard let decoded = decodeWithEncoding(sample, encoding: candidate.encoding) else {
                    totalScore -= 1_000
                    continue
                }
                decodedCount += 1
                let eval = scoreDecodedCJK(decoded, candidate: candidate)
                totalScore += eval.score
                cjkCharCount += eval.cjkCount
            }

            guard decodedCount == samples.count, cjkCharCount > 0 else { continue }

            // Small tie-breaker favoring user's preferred language order.
            totalScore += (orderedCandidates.count - priorityIndex) * 4

            if totalScore > bestScore {
                bestScore = totalScore
                bestEncoding = candidate.encoding
            }
        }

        // Require a positive score so garbage decodings never override legitimate text.
        return bestScore > 0 ? bestEncoding : nil
    }

    private static func candidateOrder(for preferredLanguages: [String]) -> [CJKEncodingCandidate] {
        var order: [CJKEncodingCandidate] = []
        for lang in preferredLanguages {
            let lower = lang.lowercased()
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
                appendUnique(.big5, to: &order)
                appendUnique(.gb18030, to: &order)
            } else if lower.hasPrefix("zh") {
                appendUnique(.gb18030, to: &order)
                appendUnique(.big5, to: &order)
            } else if lower.hasPrefix("ja") {
                appendUnique(.shiftJIS, to: &order)
            } else if lower.hasPrefix("ko") {
                appendUnique(.eucKR, to: &order)
            }
        }
        for fallback in [CJKEncodingCandidate.gb18030, .big5, .shiftJIS, .eucKR] {
            appendUnique(fallback, to: &order)
        }
        return order
    }

    private static func appendUnique(_ item: CJKEncodingCandidate, to list: inout [CJKEncodingCandidate]) {
        if !list.contains(item) {
            list.append(item)
        }
    }

    private static func scoreDecodedCJK(
        _ text: String,
        candidate: CJKEncodingCandidate
    ) -> (score: Int, cjkCount: Int) {
        var score = 0
        var cjkCount = 0
        var hanCount = 0
        var kanaCount = 0
        var hangulCount = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0xFFFD {
                return (-10_000, 0)
            }
            // Control chars (except tab/newline)
            if (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D) || (v >= 0x7F && v <= 0x9F) {
                score -= 200
            } else if v < 0x7F {
                // Normal printable ASCII
                score += 1
            } else if v >= 0x4E00 && v <= 0x9FFF {
                // CJK Unified Ideographs (common Han / Kanji / Hanja)
                hanCount += 1
                cjkCount += 1
                score += 14
            } else if (v >= 0x3040 && v <= 0x309F) || (v >= 0x30A0 && v <= 0x30FF) {
                // Hiragana / Katakana
                kanaCount += 1
                cjkCount += 1
                score += (candidate == .shiftJIS) ? 24 : 8
            } else if v >= 0xAC00 && v <= 0xD7AF {
                // Hangul Syllables
                hangulCount += 1
                cjkCount += 1
                score += (candidate == .eucKR) ? 14 : 6
            } else if (v >= 0x3000 && v <= 0x303F) || (v >= 0xFF01 && v <= 0xFF5E) {
                // CJK punctuation & fullwidth ASCII
                cjkCount += 1
                score += 8
            } else if v >= 0xFF61 && v <= 0xFF9F {
                // Half-width Katakana (common in Shift-JIS, suspicious elsewhere)
                cjkCount += 1
                score += (candidate == .shiftJIS) ? 6 : -25
            } else if v >= 0x3400 && v <= 0x4DBF {
                // CJK Extension A (rare)
                cjkCount += 1
                score += 2
            } else if (v >= 0x0370 && v <= 0x04FF) || (v >= 0x2500 && v <= 0x257F) {
                // Greek / Cyrillic / Box Drawing — classic wrong-CJK-encoding artifact (e.g. Big5 read as GBK)
                score -= 40
            } else if v >= 0xE000 && v <= 0xF8FF {
                // Private Use Area
                score -= 100
            } else if v >= 0xF900 && v <= 0xFAFF {
                // CJK Compatibility Ideographs (rare in normal tags, common artifact of wrong encoding)
                score -= 20
            } else {
                // Unusual symbols / accented Latin mixed into CJK decoding
                score -= 15
            }
        }

        // Japanese strings with genuine Kana strongly favor Shift-JIS.
        if candidate == .shiftJIS && kanaCount > 0 {
            score += kanaCount * 10
        }

        // Chinese GBK bytes decoded as EUC-KR often produce random Hangul mixed with rare Hanja;
        // real Korean song titles are predominantly Hangul without heavy Hanja mixing.
        if candidate == .eucKR && hangulCount > 0 && hanCount > 0 {
            score -= hanCount * 12
        }

        return (score, cjkCount)
    }

    private static func decodeWithEncoding(_ data: Data, encoding: String.Encoding) -> String? {
        guard let decoded = String(data: data, encoding: encoding),
              !decoded.unicodeScalars.contains(where: { $0.value == 0xFFFD }) else {
            return nil
        }
        return decoded
    }

    private static func stripTrailingNulls(_ data: Data) -> Data {
        var end = data.count
        while end > 0 && data[data.index(data.startIndex, offsetBy: end - 1)] == 0 {
            end -= 1
        }
        return Data(data.prefix(end))
    }

    private static func isPureASCII(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.value < 0x80 }
    }

    private static func containsReadableCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (v >= 0x4E00 && v <= 0x9FFF)
                || (v >= 0x3400 && v <= 0x4DBF)
                || (v >= 0x3040 && v <= 0x30FF)
                || (v >= 0xAC00 && v <= 0xD7AF)
        }
    }

    private static func isUTF8ValidNonASCII(_ data: Data) -> Bool {
        guard data.contains(where: { $0 >= 0x80 }),
              let str = String(data: data, encoding: .utf8),
              !str.unicodeScalars.contains(where: { $0.value == 0xFFFD }) else {
            return false
        }
        return true
    }

    /// Distinguishes CJK/UTF-8 mojibake bytes from legitimate Western European Latin-1 text
    /// (such as Café, Über, Björk, Champs-Élysées, Señor, Naïve).
    private static func looksLikeLatin1Mojibake(_ data: Data) -> Bool {
        let bytes = Array(data)
        var consecutiveHighBytes = 0
        var maxConsecutiveHighBytes = 0
        var c1ControlCount = 0
        var weirdSymbolCount = 0
        var highByteCount = 0

        for byte in bytes {
            if byte >= 0x80 {
                highByteCount += 1
                consecutiveHighBytes += 1
                maxConsecutiveHighBytes = max(maxConsecutiveHighBytes, consecutiveHighBytes)

                if byte <= 0x9F {
                    c1ControlCount += 1
                } else if (byte >= 0xA0 && byte <= 0xBF) || byte == 0xD7 || byte == 0xF7 {
                    // Non-letter Latin-1 symbols (¡..¿, ×, ÷) are strong mojibake indicators
                    // when paired with high bytes or embedded inside words.
                    weirdSymbolCount += 1
                }
            } else {
                consecutiveHighBytes = 0
            }
        }

        guard highByteCount > 0 else { return false }

        // C1 control characters (0x80..0x9F) never appear in valid ISO-8859-1 text.
        if c1ControlCount > 0 {
            return true
        }

        // Consecutive high bytes (>= 2) are the hallmark of double-byte CJK encodings
        // (GBK/GB18030, Big5, Shift-JIS, EUC-KR) and UTF-8.
        if maxConsecutiveHighBytes >= 2 {
            // Guard against ultra-rare French doubled accent like "créé" (only 2 identical lowercase accented vowels).
            if highByteCount == 2 && weirdSymbolCount == 0 {
                let highBytes = bytes.filter { $0 >= 0x80 }
                if highBytes.count == 2 && highBytes[0] == highBytes[1] && highBytes[0] >= 0xE0 {
                    return false
                }
            }
            return true
        }

        // Big5/GBK can have a lead byte (0xA1..0xFE) followed by an ASCII trail byte (0x40..0x7E)
        // producing Latin-1 symbols like `»OÆW` (臺灣).
        if weirdSymbolCount > 0 {
            for i in 0..<(bytes.count - 1) {
                let b = bytes[i]
                let next = bytes[i + 1]
                let isSymbol = (b >= 0xA1 && b <= 0xBF) || b == 0xD7 || b == 0xF7
                let isLikelyTrail = (next >= 0x40 && next <= 0x7E) && next != 0x20
                // Exclude legitimate currency/copyright/degree/punctuation uses like `© 2024`, `90°`, `£10`, `¡Hola!`, `¿Qué?`.
                if isSymbol && isLikelyTrail && b != 0xA1 && b != 0xBF && b != 0xA3 && b != 0xA5 && b != 0xA9 && b != 0xAE && b != 0xB0 {
                    return true
                }
            }
        }

        return false
    }

    private static func isLikelyWindows1252WesternText(_ data: Data) -> Bool {
        let cp1252Punctuation: Set<UInt8> = [0x85, 0x91, 0x92, 0x93, 0x94, 0x96, 0x97]
        let bytes = Array(data)
        var hasCP1252Punctuation = false

        for (index, byte) in bytes.enumerated() where byte >= 0x80 {
            if cp1252Punctuation.contains(byte) {
                hasCP1252Punctuation = true
                // Check adjacent bytes are ASCII (not part of a multi-byte CJK sequence).
                let prevIsHigh = index > 0 && bytes[index - 1] >= 0x80
                let nextIsHigh = index + 1 < bytes.count && bytes[index + 1] >= 0x80
                if prevIsHigh || nextIsHigh {
                    return false
                }
            } else {
                // Any other high byte means it could be CJK/Shift-JIS, not pure CP1252 punctuation.
                return false
            }
        }
        return hasCP1252Punctuation
    }

    private static func containsMacRomanMojibakeArtifacts(_ text: String) -> Bool {
        // Characters that MacOSRoman maps high bytes to, which almost never appear in normal song titles.
        let artifactScalars: Set<UInt32> = [
            0x03C0, // π
            0x221A, // √
            0x2248, // ≈
            0x2206, // ∆
            0x03A9, // Ω
            0xFB01, // ﬁ
            0xFB02, // ﬂ
            0x2030, // ‰
            0xF8FF, // 
            0x25CA, // ◊
            0x222B, // ∫
            0x2202, // ∂
            0x2211, // ∑
            0x220F, // ∏
            0x221E, // ∞
            0x2264, // ≤
            0x2265, // ≥
            0x2260, // ≠
            0x00AC, // ¬
            0x00B5, // µ
            0x0192  // ƒ
        ]
        return text.unicodeScalars.contains { artifactScalars.contains($0.value) }
    }

    private static func decodePercentEncodedUTF8IfNeeded(_ text: String) -> String {
        guard text.contains("%"),
              let decoded = text.removingPercentEncoding,
              decoded != text,
              containsReadableCJK(decoded) else {
            return text
        }
        return decoded
    }
}

// MARK: - Raw ID3v2 / ID3v1 Tag Reader

private struct RawID3Tags {
    var title: String?
    var artist: String?
    var album: String?
}

private enum ID3TagReader {
    /// Maximum ID3v2 header region to inspect (4 MB) so huge audio files are never loaded into memory.
    private static let maxID3v2ReadBytes = 4 * 1024 * 1024

    static func readTags(from url: URL) -> RawID3Tags? {
        guard url.isFileURL,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        var result = readID3v2(from: handle) ?? RawID3Tags()

        // Fill any missing fields from ID3v1 (last 128 bytes of file).
        if result.title == nil || result.artist == nil || result.album == nil {
            if let v1 = readID3v1(from: handle) {
                result.title = result.title ?? v1.title
                result.artist = result.artist ?? v1.artist
                result.album = result.album ?? v1.album
            }
        }

        if result.title == nil && result.artist == nil && result.album == nil {
            return nil
        }
        return result
    }

    private static func readID3v2(from handle: FileHandle) -> RawID3Tags? {
        guard (try? handle.seek(toOffset: 0)) != nil,
              let header = try? handle.read(upToCount: 10),
              header.count == 10,
              header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else { // "ID3"
            return nil
        }

        let majorVersion = header[3]
        guard majorVersion == 2 || majorVersion == 3 || majorVersion == 4 else { return nil }
        let flags = header[5]
        let isUnsynchronisedTag = (flags & 0x80) != 0
        let hasExtendedHeader = (flags & 0x40) != 0

        guard let tagSize = decodeSynchsafeInt(header[6], header[7], header[8], header[9]),
              tagSize > 0 else {
            return nil
        }

        let bytesToRead = min(tagSize, maxID3v2ReadBytes)
        guard var body = try? handle.read(upToCount: bytesToRead), !body.isEmpty else {
            return nil
        }

        if isUnsynchronisedTag && majorVersion < 4 {
            body = removeUnsynchronisation(body)
        }

        let bytes = Array(body)
        var offset = 0

        // Skip extended header if present (ID3v2.3 / ID3v2.4).
        if hasExtendedHeader && majorVersion >= 3 && offset + 4 <= bytes.count {
            let extSize: Int
            if majorVersion == 4 {
                extSize = decodeSynchsafeInt(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]) ?? 0
                offset += max(extSize, 4)
            } else {
                extSize = decodeBigEndianInt(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
                offset += 4 + extSize
            }
        }

        var decodedTitle: String?
        var decodedArtist: String?
        var decodedAlbum: String?

        var rawLatin1Title: Data?
        var rawLatin1Artist: Data?
        var rawLatin1Album: Data?

        let frameHeaderSize = (majorVersion == 2) ? 6 : 10

        while offset + frameHeaderSize <= bytes.count {
            // Padding starts with 0x00.
            if bytes[offset] == 0x00 { break }

            let frameID: String
            let frameSize: Int
            var frameFlags: UInt16 = 0

            if majorVersion == 2 {
                guard let id = String(bytes: bytes[offset..<(offset + 3)], encoding: .ascii) else { break }
                frameID = id
                frameSize = (Int(bytes[offset + 3]) << 16) | (Int(bytes[offset + 4]) << 8) | Int(bytes[offset + 5])
            } else {
                guard let id = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) else { break }
                frameID = id
                if majorVersion == 4 {
                    if let synchsafe = decodeSynchsafeInt(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7]),
                       offset + frameHeaderSize + synchsafe <= bytes.count {
                        frameSize = synchsafe
                    } else {
                        frameSize = decodeBigEndianInt(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                    }
                } else {
                    frameSize = decodeBigEndianInt(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                }
                frameFlags = (UInt16(bytes[offset + 8]) << 8) | UInt16(bytes[offset + 9])
            }

            offset += frameHeaderSize
            guard frameSize > 0, offset + frameSize <= bytes.count else { break }

            let rawTarget: Int?
            switch frameID {
            case "TIT2", "TT2":
                rawTarget = 0
            case "TPE1", "TP1":
                rawTarget = 1
            case "TALB", "TAL":
                rawTarget = 2
            default:
                rawTarget = nil
            }

            if let rawTarget {
                var frameData = Data(bytes[offset..<(offset + frameSize)])

                // Handle ID3v2.4 per-frame flags (data length indicator & unsynchronisation).
                if majorVersion == 4 {
                    let hasDataLengthIndicator = (frameFlags & 0x0001) != 0
                    let isFrameUnsync = (frameFlags & 0x0002) != 0
                    if hasDataLengthIndicator && frameData.count > 4 {
                        frameData = Data(frameData.dropFirst(4))
                    }
                    if isFrameUnsync || isUnsynchronisedTag {
                        frameData = removeUnsynchronisation(frameData)
                    }
                }

                if frameData.count >= 2 {
                    let encodingByte = frameData[frameData.startIndex]
                    let payload = Data(frameData.dropFirst())

                    switch encodingByte {
                    case 0x00:
                        // Declared ISO-8859-1 — defer to group-consistent CJK/UTF-8 decoding.
                        switch rawTarget {
                        case 0: if rawLatin1Title == nil && decodedTitle == nil { rawLatin1Title = payload }
                        case 1: if rawLatin1Artist == nil && decodedArtist == nil { rawLatin1Artist = payload }
                        case 2: if rawLatin1Album == nil && decodedAlbum == nil { rawLatin1Album = payload }
                        default: break
                        }
                    case 0x01:
                        if let str = decodeUTF16WithBOM(payload) {
                            assignDecoded(str, to: rawTarget, title: &decodedTitle, artist: &decodedArtist, album: &decodedAlbum)
                        }
                    case 0x02:
                        if let str = decodeUTF16(payload, bigEndian: true) {
                            assignDecoded(str, to: rawTarget, title: &decodedTitle, artist: &decodedArtist, album: &decodedAlbum)
                        }
                    case 0x03:
                        if let str = decodeUTF8Frame(payload) {
                            assignDecoded(str, to: rawTarget, title: &decodedTitle, artist: &decodedArtist, album: &decodedAlbum)
                        }
                    default:
                        break
                    }
                }
            }

            offset += frameSize
        }

        // Decode any 0x00 (Latin-1 tagged) frames together so title/artist/album share one consistent encoding.
        if rawLatin1Title != nil || rawLatin1Artist != nil || rawLatin1Album != nil {
            let groupDecoded = CJKTextDecoder.decodeConsistentRawGroup([
                rawLatin1Title,
                rawLatin1Artist,
                rawLatin1Album
            ])
            if decodedTitle == nil { decodedTitle = groupDecoded[0] }
            if decodedArtist == nil { decodedArtist = groupDecoded[1] }
            if decodedAlbum == nil { decodedAlbum = groupDecoded[2] }
        }

        return RawID3Tags(
            title: decodedTitle?.nilIfEmpty,
            artist: decodedArtist?.nilIfEmpty,
            album: decodedAlbum?.nilIfEmpty
        )
    }

    private static func readID3v1(from handle: FileHandle) -> RawID3Tags? {
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 128 else { return nil }
        guard (try? handle.seek(toOffset: fileSize - 128)) != nil,
              let tail = try? handle.read(upToCount: 128),
              tail.count == 128,
              tail[0] == 0x54, tail[1] == 0x41, tail[2] == 0x47 else { // "TAG"
            return nil
        }

        let titleBytes = Data(tail[3..<33])
        let artistBytes = Data(tail[33..<63])
        let albumBytes = Data(tail[63..<93])

        let decoded = CJKTextDecoder.decodeConsistentRawGroup([titleBytes, artistBytes, albumBytes])
        return RawID3Tags(
            title: decoded[0]?.nilIfEmpty,
            artist: decoded[1]?.nilIfEmpty,
            album: decoded[2]?.nilIfEmpty
        )
    }

    private static func assignDecoded(
        _ rawString: String,
        to index: Int,
        title: inout String?,
        artist: inout String?,
        album: inout String?
    ) {
        let cleaned = CJKTextDecoder.repairMojibakeIfNeeded(rawString)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        guard let cleaned else { return }
        switch index {
        case 0: if title == nil { title = cleaned }
        case 1: if artist == nil { artist = cleaned }
        case 2: if album == nil { album = cleaned }
        default: break
        }
    }

    private static func decodeUTF16WithBOM(_ data: Data) -> String? {
        let stripped = stripTrailingUTF16Nulls(data)
        guard stripped.count >= 2 else { return nil }
        let b0 = stripped[stripped.startIndex]
        let b1 = stripped[stripped.index(after: stripped.startIndex)]
        if b0 == 0xFF && b1 == 0xFE {
            return String(data: Data(stripped.dropFirst(2)), encoding: .utf16LittleEndian)
        }
        if b0 == 0xFE && b1 == 0xFF {
            return String(data: Data(stripped.dropFirst(2)), encoding: .utf16BigEndian)
        }
        return String(data: stripped, encoding: .utf16)
            ?? String(data: stripped, encoding: .utf16LittleEndian)
    }

    private static func decodeUTF16(_ data: Data, bigEndian: Bool) -> String? {
        let stripped = stripTrailingUTF16Nulls(data)
        guard !stripped.isEmpty else { return nil }
        return String(data: stripped, encoding: bigEndian ? .utf16BigEndian : .utf16LittleEndian)
    }

    private static func decodeUTF8Frame(_ data: Data) -> String? {
        var end = data.count
        while end > 0 && data[data.index(data.startIndex, offsetBy: end - 1)] == 0 {
            end -= 1
        }
        let stripped = Data(data.prefix(end))
        guard !stripped.isEmpty else { return nil }
        return String(data: stripped, encoding: .utf8)
            ?? CJKTextDecoder.decodeRawBytes(stripped)
    }

    private static func stripTrailingUTF16Nulls(_ data: Data) -> Data {
        var bytes = Array(data)
        while bytes.count >= 2 && bytes[bytes.count - 1] == 0 && bytes[bytes.count - 2] == 0 {
            bytes.removeLast(2)
        }
        if bytes.count % 2 == 1 && bytes.last == 0 {
            bytes.removeLast()
        }
        return Data(bytes)
    }

    private static func decodeSynchsafeInt(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int? {
        guard (b0 & 0x80) == 0, (b1 & 0x80) == 0, (b2 & 0x80) == 0, (b3 & 0x80) == 0 else {
            return nil
        }
        return (Int(b0) << 21) | (Int(b1) << 14) | (Int(b2) << 7) | Int(b3)
    }

    private static func decodeBigEndianInt(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0) << 24) | (Int(b1) << 16) | (Int(b2) << 8) | Int(b3)
    }

    private static func removeUnsynchronisation(_ data: Data) -> Data {
        let bytes = Array(data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            output.append(bytes[i])
            if bytes[i] == 0xFF && i + 1 < bytes.count && bytes[i + 1] == 0x00 {
                i += 2
            } else {
                i += 1
            }
        }
        return Data(output)
    }
}

// MARK: - AudioMetadataExtractor

enum AudioMetadataExtractor {
    static func extract(from url: URL) async -> ExtractedAudioMetadata {
        let asset = AVURLAsset(url: url)

        var duration: TimeInterval = 0
        if let loadedDuration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(loadedDuration)
            if seconds.isFinite && seconds > 0 {
                duration = seconds
            }
        }

        var avTitle: String?
        var avArtist: String?
        var avAlbum: String?
        var artworkData: Data?

        if let commonMetadata = try? await asset.load(.commonMetadata) {
            for item in commonMetadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if avTitle == nil {
                        avTitle = try? await item.load(.stringValue)
                    }
                case .commonKeyArtist:
                    if avArtist == nil {
                        avArtist = try? await item.load(.stringValue)
                    }
                case .commonKeyAlbumName:
                    if avAlbum == nil {
                        avAlbum = try? await item.load(.stringValue)
                    }
                case .commonKeyArtwork:
                    if artworkData == nil {
                        artworkData = try? await item.load(.dataValue)
                    }
                default:
                    break
                }
            }
        }

        // Prefer direct raw ID3v2/ID3v1 decoding (handles legacy GBK/GB18030, Big5, Shift-JIS, EUC-KR
        // without AVFoundation's lossy ISO-8859-1 / MacRoman conversion), falling back to repaired AVAsset metadata.
        let id3Tags = ID3TagReader.readTags(from: url)
        let repairedAV = CJKTextDecoder.repairConsistentGroup([avTitle, avArtist, avAlbum])

        let title = (id3Tags?.title ?? repairedAV[0])?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let artist = (id3Tags?.artist ?? repairedAV[1])?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let album = (id3Tags?.album ?? repairedAV[2])?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        return ExtractedAudioMetadata(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            artworkData: artworkData
        )
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
