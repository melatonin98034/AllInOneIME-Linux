import Foundation

/// The little WAV work voice input needs: wrapping raw PCM (what `arecord` is now asked for, so a
/// growing recording can be read while it grows) in the header whisper.cpp wants, and taking a WAV
/// (the file source's) back apart into its PCM and its prefix slices — the pieces the live partial
/// passes are made of (`LinuxVoice.swift`).
public enum LinuxWAV {
    /// A complete WAV holding `pcm` (16-bit little-endian samples), its header written by hand:
    /// RIFF/fmt/data, nothing else — all whisper.cpp reads.
    public static func wrap(pcm: Data, sampleRate: Int = 16000, channels: Int = 1) -> Data {
        var data = Data()
        func tag(_ string: String) { data.append(contentsOf: string.utf8) }
        func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        tag("RIFF"); u32(UInt32(36 + pcm.count)); tag("WAVE")
        tag("fmt "); u32(16); u16(1); u16(UInt16(channels))
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * channels * 2)); u16(UInt16(channels * 2)); u16(16)
        tag("data"); u32(UInt32(pcm.count))
        data.append(pcm)
        return data
    }

    /// A WAV's PCM and sample rate: walks its chunks to the `fmt ` one's rate and the `data` one's
    /// bytes. Nil when the data is not a WAV with both.
    public static func pcm(of wav: Data) -> (pcm: Data, sampleRate: Int)? {
        let bytes = [UInt8](wav)
        guard bytes.count >= 44, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else { return nil }
        var rate: Int?
        var pcm: Data?
        var offset = 12
        while offset + 8 <= bytes.count {
            let name = String(bytes: bytes[offset..<offset + 4], encoding: .ascii) ?? ""
            let size = Int(bytes[offset + 4]) | Int(bytes[offset + 5]) << 8 | Int(bytes[offset + 6]) << 16 | Int(bytes[offset + 7]) << 24
            let body = offset + 8
            guard body + size <= bytes.count else { break }
            if name == "fmt ", size >= 16 {
                rate = Int(bytes[body + 4]) | Int(bytes[body + 5]) << 8 | Int(bytes[body + 6]) << 16 | Int(bytes[body + 7]) << 24
            } else if name == "data" {
                pcm = Data(bytes[body..<body + size])
            }
            offset = body + size + (size % 2)
        }
        guard let rate, let pcm else { return nil }
        return (pcm, rate)
    }

    /// The first `fraction` of a PCM buffer, cut on a sample boundary (whole 2-byte samples only).
    public static func prefix(of pcm: Data, fraction: Double) -> Data {
        let count = max(0, min(pcm.count, Int(Double(pcm.count) * fraction))) & ~1
        return pcm.prefix(count)
    }
}
