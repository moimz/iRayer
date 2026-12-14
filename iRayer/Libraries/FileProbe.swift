import Foundation

/// 파일 머리글에서 길이·해상도·코덱·트랙을 읽는다 (VLC 없이, 2026-12-14 사용자).
/// 훑기가 해시를 만들려고 이미 읽은 앞뒤 64KB 를 먼저 쓰고, 모자라면(MP4 목차가 뒤에 있을 때 등) 조금 더 읽는다.
/// - MKV·WebM: Info(길이)·Tracks(트랙마다 코덱·언어·해상도·채널·HDR)
/// - MP4·MOV: moov 의 mvhd(길이)·트랙마다 stsd(코덱·해상도·채널)·mdhd(언어)
/// - AVI: hdrl 의 스트림 머리글
/// - TS·M2TS: PMT(스트림 종류·언어), 앞뒤의 PCR 차로 대략의 길이 (해상도는 모른다)
/// 모르는 형식이나 못 읽으면 nil (재생할 때 채운다)
nonisolated enum FileProbe {
    typealias Reader = @Sendable (Range<Int64>) async throws -> Data

    static func probe(name: String, size: Int64, head: Data, tail: Data, read: @escaping Reader) async -> FileInfo? {
        let source = Source(size: size, read: read)
        source.add(head, at: 0)
        source.add(tail, at: max(0, size - Int64(tail.count)))
        let bytes = [UInt8](head.prefix(16))
        do {
            if bytes.count >= 4, bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 {
                return try await Matroska.probe(source)
            }
            if bytes.count >= 12, String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF",
               String(decoding: bytes[8..<12], as: UTF8.self).hasPrefix("AVI") {
                return AVI.probe([UInt8](head))
            }
            if bytes.count >= 8, ["ftyp", "moov", "mdat", "free", "wide", "skip"].contains(String(decoding: bytes[4..<8], as: UTF8.self)) {
                return try await MP4.probe(source)
            }
            if let info = TS.probe([UInt8](head), tail: [UInt8](tail)) { return info }
        } catch {}
        return nil
    }

    // MARK: - 범위 읽기 (읽은 조각을 모아 둔다)

    nonisolated final class Source: @unchecked Sendable {
        let size: Int64
        private let read: Reader
        private var pieces: [(start: Int64, data: Data)] = []
        /// 너무 많이 읽지 않게 (한 파일에 이만큼까지)
        private var budget: Int64 = 8 << 20

        init(size: Int64, read: @escaping Reader) {
            self.size = size
            self.read = read
        }

        func add(_ data: Data, at start: Int64) {
            guard !data.isEmpty else { return }
            pieces.append((start, data))
        }

        /// range 의 바이트 (파일 끝을 넘으면 잘라서). 가진 조각 안이면 읽지 않는다. 모자라면 최소 64KB 씩 읽는다
        func bytes(_ range: Range<Int64>) async throws -> [UInt8] {
            let range = max(0, range.lowerBound)..<min(size, range.upperBound)
            guard !range.isEmpty else { return [] }
            for piece in pieces where piece.start <= range.lowerBound && range.upperBound <= piece.start + Int64(piece.data.count) {
                let from = Int(range.lowerBound - piece.start)
                return [UInt8](piece.data[piece.data.startIndex + from..<piece.data.startIndex + from + range.count])
            }
            let fetch = range.lowerBound..<min(size, max(range.upperBound, range.lowerBound + 65_536))
            budget -= Int64(fetch.count)
            guard budget >= 0 else { throw CancellationError() }
            let data = try await read(fetch)
            add(data, at: fetch.lowerBound)
            return [UInt8](data.prefix(range.count))
        }
    }

    // MARK: - 공통

    static func be(_ b: [UInt8], _ i: Int, _ n: Int) -> UInt64 {
        guard i >= 0, i + n <= b.count else { return 0 }
        var v: UInt64 = 0
        for k in 0..<n { v = v << 8 | UInt64(b[i + k]) }
        return v
    }

    static func le(_ b: [UInt8], _ i: Int, _ n: Int) -> UInt64 {
        guard i >= 0, i + n <= b.count else { return 0 }
        var v: UInt64 = 0
        for k in (0..<n).reversed() { v = v << 8 | UInt64(b[i + k]) }
        return v
    }

    static func text(_ b: [UInt8], _ i: Int, _ n: Int) -> String {
        guard i >= 0, i + n <= b.count else { return "" }
        return String(decoding: b[i..<i + n], as: UTF8.self)
    }

    // MARK: - Matroska (MKV·WebM)

    nonisolated enum Matroska {
        static let segment: UInt32 = 0x18538067, seekHead: UInt32 = 0x114D9B74, info: UInt32 = 0x1549A966
        static let tracks: UInt32 = 0x1654AE6B, cluster: UInt32 = 0x1F43B675

        /// EBML 가변 길이 정수 (id 는 표시 비트를 남기고, 크기는 뺀다). 크기가 "모름"(모두 1)이면 value = nil
        static func vint(_ b: [UInt8], _ i: Int, keepMarker: Bool) -> (value: UInt64?, length: Int)? {
            guard i < b.count, b[i] != 0 else { return nil }
            let length = b[i].leadingZeroBitCount + 1
            guard length <= 8, i + length <= b.count else { return nil }
            var value = UInt64(keepMarker ? b[i] : b[i] & (0xFF >> length))
            var allOnes = value == UInt64(0xFF >> length)
            for k in 1..<length {
                value = value << 8 | UInt64(b[i + k])
                if b[i + k] != 0xFF { allOnes = false }
            }
            return (!keepMarker && allOnes ? nil : value, length)
        }

        /// b 의 range 안 원소들 (id, 내용 범위)
        static func elements(_ b: [UInt8], _ range: Range<Int>) -> [(id: UInt32, body: Range<Int>)] {
            var result: [(UInt32, Range<Int>)] = []
            var i = range.lowerBound
            while i < range.upperBound {
                guard let id = vint(b, i, keepMarker: true), let size = vint(b, i + id.length, keepMarker: false) else { break }
                let start = i + id.length + size.length
                let end = size.value.map { min(range.upperBound, start + Int(min($0, UInt64(Int32.max)))) } ?? range.upperBound
                guard start <= end else { break }
                result.append((UInt32(id.value ?? 0), start..<end))
                i = end
            }
            return result
        }

        static func uint(_ b: [UInt8], _ r: Range<Int>) -> UInt64 { be(b, r.lowerBound, min(r.count, 8)) }

        static func float(_ b: [UInt8], _ r: Range<Int>) -> Double? {
            switch r.count {
            case 4: Double(Float(bitPattern: UInt32(be(b, r.lowerBound, 4))))
            case 8: Double(bitPattern: be(b, r.lowerBound, 8))
            default: nil
            }
        }

        static func string(_ b: [UInt8], _ r: Range<Int>) -> String {
            String(decoding: b[r].prefix { $0 != 0 }, as: UTF8.self)
        }

        static func probe(_ source: Source) async throws -> FileInfo? {
            // EBML 머리 건너뛰고 Segment 찾기
            var head = try await source.bytes(0..<64)
            guard let ebmlID = vint(head, 0, keepMarker: true), let ebmlSize = vint(head, ebmlID.length, keepMarker: false),
                  let ebmlLength = ebmlSize.value else { return nil }
            let segmentAt = Int64(ebmlID.length + ebmlSize.length) + Int64(ebmlLength)
            head = try await source.bytes(segmentAt..<segmentAt + 16)
            guard let segID = vint(head, 0, keepMarker: true), UInt32(segID.value ?? 0) == segment,
                  let segSize = vint(head, segID.length, keepMarker: false) else { return nil }
            let dataStart = segmentAt + Int64(segID.length + segSize.length)
            let dataEnd = segSize.value.map { min(source.size, dataStart + Int64($0)) } ?? source.size

            var infoBody: [UInt8]?, tracksBody: [UInt8]?
            var seeks: [UInt32: Int64] = [:]
            /// 맨 위 원소 하나를 통째로 읽는다 (4MB 까지)
            func load(at position: Int64) async throws -> (id: UInt32, body: [UInt8], next: Int64?)? {
                let header = try await source.bytes(position..<position + 12)
                guard let id = vint(header, 0, keepMarker: true), let size = vint(header, id.length, keepMarker: false) else { return nil }
                let start = position + Int64(id.length + size.length)
                let elementID = UInt32(id.value ?? 0)
                guard let length = size.value else { return (elementID, [], nil) }
                let wanted = [info, tracks, seekHead].contains(elementID)
                let body = wanted && length <= 4 << 20 ? try await source.bytes(start..<start + Int64(length)) : []
                return (elementID, body, start + Int64(length))
            }

            var position = dataStart
            for _ in 0..<64 where position < dataEnd && (infoBody == nil || tracksBody == nil) {
                guard let element = try await load(at: position) else { break }
                switch element.id {
                case info: infoBody = element.body
                case tracks: tracksBody = element.body
                case seekHead:
                    for seek in elements(element.body, 0..<element.body.count) where seek.id == 0x4DBB {
                        var target: UInt32 = 0, offset: Int64 = -1
                        for field in elements(element.body, seek.body) {
                            if field.id == 0x53AB { target = UInt32(uint(element.body, field.body)) }
                            if field.id == 0x53AC { offset = Int64(uint(element.body, field.body)) }
                        }
                        if offset >= 0 { seeks[target] = dataStart + offset }
                    }
                default: break
                }
                if element.id == cluster { break }
                guard let next = element.next else { break }
                position = next
            }
            // 앞쪽에 없으면 SeekHead 가 알려 준 곳에서
            if infoBody == nil, let at = seeks[info], let element = try await load(at: at), element.id == info { infoBody = element.body }
            if tracksBody == nil, let at = seeks[tracks], let element = try await load(at: at), element.id == tracks { tracksBody = element.body }
            guard infoBody != nil || tracksBody != nil else { return nil }

            var result = FileInfo()
            if let b = infoBody {
                var scale = 1_000_000.0, duration: Double?
                for e in elements(b, 0..<b.count) {
                    if e.id == 0x2AD7B1 { scale = Double(uint(b, e.body)) }
                    if e.id == 0x4489 { duration = float(b, e.body) }
                }
                if let duration, duration > 0 { result.duration = duration * scale / 1_000_000_000 }
            }
            if let b = tracksBody {
                for entry in elements(b, 0..<b.count) where entry.id == 0xAE {
                    track(b, entry.body, into: &result)
                }
            }
            return result
        }

        private static func track(_ b: [UInt8], _ range: Range<Int>, into result: inout FileInfo) {
            var type: UInt64 = 0, codecID = "", language: String?, bcp47: String?, name: String?
            var isDefault = true, forced = false, privateData: Range<Int>?
            var width: Int?, height: Int?, channels: Int?, transfer: UInt64?, dolby = false
            for e in elements(b, range) {
                switch e.id {
                case 0x83: type = uint(b, e.body)
                case 0x86: codecID = string(b, e.body)
                case 0x22B59C: language = string(b, e.body)
                case 0x22B59D: bcp47 = string(b, e.body)
                case 0x536E: name = string(b, e.body)
                case 0x88: isDefault = uint(b, e.body) != 0
                case 0x55AA: forced = uint(b, e.body) != 0
                case 0x63A2: privateData = e.body
                case 0xE0:
                    for v in elements(b, e.body) {
                        if v.id == 0xB0 { width = Int(uint(b, v.body)) }
                        if v.id == 0xBA { height = Int(uint(b, v.body)) }
                        if v.id == 0x55B0 {
                            for c in elements(b, v.body) where c.id == 0x55BA { transfer = uint(b, c.body) }
                        }
                    }
                case 0xE1:
                    for a in elements(b, e.body) where a.id == 0x9F { channels = Int(uint(b, a.body)) }
                case 0x41E4:
                    for m in elements(b, e.body) where m.id == 0x41E7 {
                        let kind = uint(b, m.body)
                        if kind == 0x64766343 || kind == 0x64767643 { dolby = true }  // dvcC, dvvC
                    }
                default: break
                }
            }
            // 언어: BCP47 이 있으면 그 앞부분, 없으면 ISO 639-2 (없으면 eng 가 기본)
            let lang = bcp47.map { String($0.prefix { $0 != "-" }) } ?? language ?? "eng"
            switch type {
            case 1 where result.videoCodec == nil:
                var codec = videoCodec(codecID)
                if codecID == "V_MS/VFW/FOURCC", let p = privateData, p.count >= 20 {
                    codec = text(b, p.lowerBound + 16, 4).lowercased()
                }
                result.videoCodec = codec
                result.width = width
                result.height = height
                result.hdr = dolby ? "DV" : transfer == 16 ? "HDR10" : transfer == 18 ? "HLG" : nil
            case 2:
                result.audio.append(FileInfo.Track(codec: audioCodec(codecID), channels: channels, language: lang, name: name,
                                                   isDefault: isDefault, forced: nil))
            case 17:
                result.subtitles.append(FileInfo.Track(codec: subtitleCodec(codecID), language: lang, name: name,
                                                       isDefault: isDefault, forced: forced))
            default: break
            }
        }

        static func videoCodec(_ id: String) -> String {
            if id.hasPrefix("V_MPEG4/ISO/AVC") { return "h264" }
            if id.hasPrefix("V_MPEGH/ISO/HEVC") { return "hevc" }
            if id.hasPrefix("V_MPEG4/ISO") { return "mp4v" }
            if id.hasPrefix("V_MPEG2") || id.hasPrefix("V_MPEG1") { return "mpgv" }
            return ["V_AV1": "av01", "V_VP9": "vp90", "V_VP8": "vp80", "V_MS/VFW/FOURCC": "avi"][id]
                ?? id.replacingOccurrences(of: "V_", with: "").lowercased()
        }

        static func audioCodec(_ id: String) -> String {
            if id.hasPrefix("A_AAC") { return "mp4a" }
            if id.hasPrefix("A_DTS") { return "dts" }
            if id.hasPrefix("A_PCM") { return "araw" }
            if id.hasPrefix("A_MPEG/L") { return "mpga" }
            return ["A_AC3": "a52", "A_EAC3": "eac3", "A_E-AC-3": "eac3", "A_TRUEHD": "truehd", "A_OPUS": "opus",
                    "A_VORBIS": "vorb", "A_FLAC": "flac", "A_ALAC": "alac"][id]
                ?? id.replacingOccurrences(of: "A_", with: "").lowercased()
        }

        static func subtitleCodec(_ id: String) -> String {
            ["S_TEXT/UTF8": "srt", "S_TEXT/ASCII": "srt", "S_TEXT/ASS": "ass", "S_TEXT/SSA": "ass", "S_ASS": "ass", "S_SSA": "ass",
             "S_HDMV/PGS": "pgs", "S_VOBSUB": "vobsub", "S_TEXT/WEBVTT": "vtt", "S_DVBSUB": "dvbsub"][id]
                ?? id.replacingOccurrences(of: "S_", with: "").lowercased()
        }
    }

    // MARK: - MP4·MOV

    nonisolated enum MP4 {
        /// 상자 머리 (종류, 내용 범위). 파일의 어디든
        static func box(_ source: Source, at offset: Int64, limit: Int64) async throws -> (type: String, body: Range<Int64>)? {
            guard offset + 8 <= limit else { return nil }
            let h = try await source.bytes(offset..<offset + 16)
            guard h.count >= 8 else { return nil }
            var size = Int64(be(h, 0, 4)), header: Int64 = 8
            if size == 1 {
                guard h.count >= 16 else { return nil }
                size = Int64(be(h, 8, 8))
                header = 16
            } else if size == 0 {
                size = limit - offset
            }
            guard size >= header, offset + size <= limit else { return nil }
            return (text(h, 4, 4), offset + header..<offset + size)
        }

        static func children(_ source: Source, _ range: Range<Int64>, stopAt: String? = nil) async throws -> [(type: String, body: Range<Int64>)] {
            var result: [(String, Range<Int64>)] = []
            var offset = range.lowerBound
            for _ in 0..<64 {
                guard let child = try await box(source, at: offset, limit: range.upperBound) else { break }
                result.append(child)
                if child.type == stopAt { break }
                offset = child.body.upperBound
            }
            return result
        }

        static func probe(_ source: Source) async throws -> FileInfo? {
            guard let moov = try await children(source, 0..<source.size, stopAt: "moov").first(where: { $0.type == "moov" }) else { return nil }
            var result = FileInfo()
            for child in try await children(source, moov.body) {
                switch child.type {
                case "mvhd":
                    let b = try await source.bytes(child.body.lowerBound..<child.body.lowerBound + 32)
                    let v1 = b.first == 1
                    let scale = Double(be(b, v1 ? 20 : 12, 4))
                    let duration = Double(be(b, v1 ? 24 : 16, v1 ? 8 : 4))
                    if scale > 0, duration > 0 { result.duration = duration / scale }
                case "trak":
                    try await track(source, child.body, into: &result)
                default: break
                }
            }
            return result
        }

        private static func track(_ source: Source, _ range: Range<Int64>, into result: inout FileInfo) async throws {
            guard let mdia = try await children(source, range).first(where: { $0.type == "mdia" }) else { return }
            var handler = "", language: String?, stsd: [UInt8]?
            for child in try await children(source, mdia.body) {
                switch child.type {
                case "hdlr":
                    handler = text(try await source.bytes(child.body.lowerBound..<child.body.lowerBound + 12), 8, 4)
                case "mdhd":
                    let b = try await source.bytes(child.body.lowerBound..<child.body.lowerBound + 36)
                    let code = Int(be(b, b.first == 1 ? 32 : 20, 2))
                    let letters = [(code >> 10) & 31, (code >> 5) & 31, code & 31].map { Character(UnicodeScalar(UInt8($0 + 0x60))) }
                    if code != 0, code != 0x7FFF { language = String(letters) }
                case "minf":
                    guard let stbl = try await children(source, child.body).first(where: { $0.type == "stbl" }),
                          let found = try await children(source, stbl.body, stopAt: "stsd").first(where: { $0.type == "stsd" }) else { continue }
                    stsd = try await source.bytes(found.body.lowerBound..<min(found.body.upperBound, found.body.lowerBound + 4096))
                default: break
                }
            }
            // stsd: 판·표시(4) 개수(4) 첫 항목 [크기(4) 종류(4) 내용]
            guard let b = stsd, b.count >= 16 else { return }
            let type = text(b, 12, 4), entry = 16, entryEnd = min(b.count, 8 + Int(be(b, 8, 4)))
            let lang = language == "und" ? nil : language
            switch handler {
            case "vide" where result.videoCodec == nil:
                result.videoCodec = videoCodec(type)
                result.width = Int(be(b, entry + 24, 2))
                result.height = Int(be(b, entry + 26, 2))
                // 영상 항목 뒤의 상자들: 돌비 비전(dvcC·dvvC), 색(colr nclx 의 전달 특성)
                var i = entry + 78
                var dolby = ["dvh1", "dvhe", "dva1", "dvav"].contains(type)
                while i + 8 <= entryEnd {
                    let size = Int(be(b, i, 4)), kind = text(b, i + 4, 4)
                    guard size >= 8 else { break }
                    if kind == "dvcC" || kind == "dvvC" { dolby = true }
                    if kind == "colr", text(b, i + 8, 4) == "nclx" {
                        let transfer = be(b, i + 14, 2)
                        if transfer == 16 { result.hdr = "HDR10" }
                        if transfer == 18 { result.hdr = "HLG" }
                    }
                    i += size
                }
                if dolby { result.hdr = "DV" }
            case "soun":
                result.audio.append(FileInfo.Track(codec: audioCodec(type), channels: Int(be(b, entry + 16, 2)), language: lang,
                                                   isDefault: result.audio.isEmpty))
            case "sbtl", "text", "subt", "subp":
                result.subtitles.append(FileInfo.Track(codec: type.lowercased(), language: lang))
            default: break
            }
        }

        static func videoCodec(_ type: String) -> String {
            switch type {
            case "avc1", "avc3": "h264"
            case "hvc1", "hev1", "dvh1", "dvhe": "hevc"
            case "vp09": "vp90"
            default: type.lowercased()
            }
        }

        static func audioCodec(_ type: String) -> String {
            switch type {
            case "ac-3": "a52"
            case "ec-3": "eac3"
            case "dtsc", "dtsh", "dtsl", "dtse": "dts"
            case "Opus": "opus"
            case "fLaC": "flac"
            case ".mp3": "mpga"
            case "lpcm", "sowt", "twos": "araw"
            default: type.lowercased()
            }
        }
    }

    // MARK: - AVI

    nonisolated enum AVI {
        static func probe(_ b: [UInt8]) -> FileInfo? {
            var result = FileInfo()
            var found = false
            /// RIFF 덩어리들 (LIST 는 안으로)
            func walk(_ range: Range<Int>) {
                var i = range.lowerBound
                while i + 8 <= range.upperBound {
                    let id = text(b, i, 4), size = Int(le(b, i + 4, 4)), body = i + 8
                    if id == "LIST" {
                        let kind = text(b, body, 4)
                        if kind == "hdrl" || kind == "strl" {
                            if kind == "strl" { stream(body + 4..<min(range.upperBound, body + size)) }
                            else { walk(body + 4..<min(range.upperBound, body + size)) }
                        }
                        if kind == "movi" { return }
                    } else if id == "avih" {
                        result.width = Int(le(b, body + 32, 4))
                        result.height = Int(le(b, body + 36, 4))
                    }
                    i = body + size + (size & 1)
                }
            }
            func stream(_ range: Range<Int>) {
                var strh: Int?, strf: Int?
                var i = range.lowerBound
                while i + 8 <= range.upperBound {
                    let id = text(b, i, 4), size = Int(le(b, i + 4, 4))
                    if id == "strh" { strh = i + 8 }
                    if id == "strf" { strf = i + 8 }
                    i += 8 + size + (size & 1)
                }
                guard let h = strh else { return }
                let type = text(b, h, 4)
                if type == "vids", result.videoCodec == nil {
                    found = true
                    let scale = Double(le(b, h + 20, 4)), rate = Double(le(b, h + 24, 4)), length = Double(le(b, h + 32, 4))
                    if scale > 0, rate > 0, length > 0 { result.duration = length * scale / rate }
                    let fourCC = strf.map { text(b, $0 + 16, 4) } ?? text(b, h + 4, 4)
                    let codec = fourCC.lowercased().trimmingCharacters(in: .whitespaces)
                    result.videoCodec = ["x264": "h264", "avc1": "h264", "fmp4": "mp4v", "mp4v": "mp4v"][codec] ?? codec
                    if let f = strf, result.width == nil || result.width == 0 {
                        result.width = Int(le(b, f + 4, 4))
                        result.height = Int(le(b, f + 8, 4))
                    }
                } else if type == "auds", let f = strf {
                    let tag = le(b, f, 2)
                    let codec = [0x55: "mpga", 0x50: "mpga", 0x2000: "a52", 0x2001: "dts", 0xFF: "mp4a", 0x1610: "mp4a",
                                 0x1: "araw", 0x161: "wma2", 0x162: "wma2"][Int(tag)] ?? String(format: "0x%04x", Int(tag))
                    result.audio.append(FileInfo.Track(codec: codec, channels: Int(le(b, f + 2, 2)), isDefault: result.audio.isEmpty))
                }
            }
            walk(12..<b.count)
            return found ? result : nil
        }
    }

    // MARK: - MPEG-TS·M2TS

    nonisolated enum TS {
        /// 묶음 크기(188, M2TS 는 192)와 첫 묶음 위치
        static func sync(_ b: [UInt8]) -> (start: Int, size: Int)? {
            for size in [188, 192] {
                for start in 0..<min(size, b.count) where b[start] == 0x47 {
                    if start + size * 2 < b.count, b[start + size] == 0x47, b[start + size * 2] == 0x47 { return (start, size) }
                }
            }
            return nil
        }

        /// 묶음들 (pid, 시작 표시, 묶음 범위)
        static func packets(_ b: [UInt8]) -> [(pid: Int, start: Bool, at: Int)] {
            guard let (first, size) = sync(b) else { return [] }
            var result: [(Int, Bool, Int)] = []
            var i = first
            while i + 188 <= b.count {
                if b[i] == 0x47 { result.append(((Int(b[i + 1]) & 0x1F) << 8 | Int(b[i + 2]), b[i + 1] & 0x40 != 0, i)) }
                i += size
            }
            return result
        }

        /// 묶음의 내용 시작 (적응 필드 건너뛰고)
        static func payload(_ b: [UInt8], _ at: Int) -> Int? {
            let control = (b[at + 3] >> 4) & 3
            guard control & 1 != 0 else { return nil }
            let start = control & 2 != 0 ? at + 5 + Int(b[at + 4]) : at + 4
            return start < min(b.count, at + 188) ? start : nil
        }

        static func pcr(_ b: [UInt8], _ at: Int) -> Double? {
            guard (b[at + 3] >> 4) & 2 != 0, b[at + 4] >= 7, b[at + 5] & 0x10 != 0 else { return nil }
            let base = UInt64(b[at + 6]) << 25 | UInt64(b[at + 7]) << 17 | UInt64(b[at + 8]) << 9 | UInt64(b[at + 9]) << 1 | UInt64(b[at + 10] >> 7)
            return Double(base)
        }

        static func probe(_ head: [UInt8], tail: [UInt8]) -> FileInfo? {
            let list = packets(head)
            guard list.count > 10 else { return nil }
            // PAT → PMT pid
            var pmtPID: Int?
            for p in list where p.pid == 0 && p.start {
                guard let s = payload(head, p.at) else { continue }
                let t = s + 1 + Int(head[s])
                let length = Int(be(head, t + 1, 2)) & 0x0FFF
                var i = t + 8
                while i + 4 <= min(head.count, t + 3 + length - 4) {
                    if be(head, i, 2) != 0 { pmtPID = Int(be(head, i + 2, 2)) & 0x1FFF; break }
                    i += 4
                }
                if pmtPID != nil { break }
            }
            guard let pmtPID else { return nil }
            var result = FileInfo()
            var pcrPID: Int?
            for p in list where p.pid == pmtPID && p.start {
                guard let s = payload(head, p.at) else { continue }
                let t = s + 1 + Int(head[s])
                let length = Int(be(head, t + 1, 2)) & 0x0FFF
                let end = min(head.count, t + 3 + length - 4)
                pcrPID = Int(be(head, t + 8, 2)) & 0x1FFF
                var i = t + 12 + (Int(be(head, t + 10, 2)) & 0x0FFF)
                while i + 5 <= end {
                    let type = head[i], infoLength = Int(be(head, i + 3, 2)) & 0x0FFF
                    var language: String?, private06: String?
                    var d = i + 5
                    while d + 2 <= min(end, i + 5 + infoLength) {
                        let tag = head[d], dl = Int(head[d + 1])
                        if tag == 0x0A, dl >= 3 { language = text(head, d + 2, 3) }
                        if tag == 0x6A { private06 = "a52" }
                        if tag == 0x7A { private06 = "eac3" }
                        if tag == 0x7B { private06 = "dts" }
                        if tag == 0x59 { private06 = "dvbsub"; if dl >= 3 { language = text(head, d + 2, 3) } }
                        d += 2 + dl
                    }
                    switch type {
                    case 0x1B: result.videoCodec = result.videoCodec ?? "h264"
                    case 0x24: result.videoCodec = result.videoCodec ?? "hevc"
                    case 0x01, 0x02: result.videoCodec = result.videoCodec ?? "mpgv"
                    case 0xEA: result.videoCodec = result.videoCodec ?? "vc-1"
                    case 0x0F, 0x11: result.audio.append(FileInfo.Track(codec: "mp4a", language: language))
                    case 0x03, 0x04: result.audio.append(FileInfo.Track(codec: "mpga", language: language))
                    case 0x81: result.audio.append(FileInfo.Track(codec: "a52", language: language))
                    case 0x84, 0x87, 0xA1: result.audio.append(FileInfo.Track(codec: "eac3", language: language))
                    case 0x82, 0x85, 0x86, 0xA2: result.audio.append(FileInfo.Track(codec: "dts", language: language))
                    case 0x83: result.audio.append(FileInfo.Track(codec: "truehd", language: language))
                    case 0x80: result.audio.append(FileInfo.Track(codec: "araw", language: language))
                    case 0x90: result.subtitles.append(FileInfo.Track(codec: "pgs", language: language))
                    case 0x06:
                        if let codec = private06 {
                            if codec == "dvbsub" { result.subtitles.append(FileInfo.Track(codec: codec, language: language)) }
                            else { result.audio.append(FileInfo.Track(codec: codec, language: language)) }
                        }
                    default: break
                    }
                    i += 5 + infoLength
                }
                break
            }
            if !result.audio.isEmpty { result.audio[0].isDefault = true }
            // 길이: 앞의 첫 PCR 과 뒤의 마지막 PCR 차 (대략)
            if let pcrPID,
               let first = list.lazy.filter({ $0.pid == pcrPID }).compactMap({ pcr(head, $0.at) }).first,
               let last = packets(tail).filter({ $0.pid == pcrPID }).compactMap({ pcr(tail, $0.at) }).last {
                var span = last - first
                if span < 0 { span += Double(UInt64(1) << 33) }
                let seconds = span / 90_000
                if seconds > 0, seconds < 24 * 3600 { result.duration = seconds }
            }
            guard result.videoCodec != nil || !result.audio.isEmpty else { return nil }
            return result
        }
    }
}
