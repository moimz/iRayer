import Foundation

/// HLS 조각이 끝까지 온 것인지 본다 (2026-12-27, 사용자: 받다가 잘린 조각 하나 때문에 영상을 합치지 못했다).
/// 압축해서 보내는 서버는 크기를 알려 주지 않아, 중간에 끊겨도 다 받은 것으로 온다 → 내용의 모양으로 가린다
nonisolated enum SegmentCheck {
    private static let packet = 188
    private static let boxes: Set<String> = ["ftyp", "styp", "moof", "sidx", "emsg", "prft"]

    /// TS 는 188바이트 묶음으로, MP4 조각은 상자의 끝으로 딱 떨어져야 한다. 모르는 모양이면 온전한 것으로 본다
    static func isWhole(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        if isTS(data) { return data.count % packet == 0 }
        guard data.count >= 8, boxes.contains(name(data, at: 0)) else { return true }
        var offset = 0
        while offset < data.count {
            guard offset + 8 <= data.count else { return false }
            var size = number(data, at: offset, bytes: 4)
            if size == 0 { return true }   // 끝까지라는 뜻
            if size == 1 {
                guard offset + 16 <= data.count else { return false }
                size = number(data, at: offset + 8, bytes: 8)
            }
            guard size >= 8, size <= UInt64(data.count - offset) else { return false }
            offset += Int(size)
        }
        return true
    }

    /// 다시 받아도 잘려 있으면 끝의 반쪽 TS 묶음만 뗀다 (뒤 조각이 어긋나지 않게)
    static func trimmed(_ data: Data) -> Data {
        guard isTS(data) else { return data }
        let extra = data.count % packet
        guard extra > 0, data[data.startIndex + data.count - extra] == 0x47 else { return data }
        return Data(data.dropLast(extra))
    }

    private static func isTS(_ data: Data) -> Bool {
        data.count > packet && data[data.startIndex] == 0x47 && data[data.startIndex + packet] == 0x47
    }

    private static func name(_ data: Data, at offset: Int) -> String {
        let start = data.startIndex + offset + 4
        return String(decoding: data[start..<start + 4], as: UTF8.self)
    }

    private static func number(_ data: Data, at offset: Int, bytes: Int) -> UInt64 {
        let start = data.startIndex + offset
        return data[start..<start + bytes].reduce(0) { $0 << 8 | UInt64($1) }
    }
}
