import Foundation

/// The little WAV work voice input needs: wrapping raw PCM (what `arecord` is now asked for, so a
/// growing recording can be read while it grows) in the header whisper.cpp wants, and taking a WAV
/// (the file source's) back apart into its PCM and its prefix slices — the pieces the live partial
/// passes are made of (`LinuxVoice.swift`).
///
/// A WAV handed to `pcm(of:)` is untrusted input (a test file today, a user's recording
/// tomorrow), so it is validated before it is believed: the fmt chunk must say a format this
/// shell converts (integer PCM 8/16/24/32-bit or 32-bit float), 1–8 channels, a sample rate
/// a recognizer could mean, and the data chunk must fit in the bytes actually present —
/// RF64's 64-bit sizes included. What comes out is always 16-bit mono, channels averaged
/// down, so the wrap that follows never mislabels stereo as mono at half speed.
public enum LinuxWAV {
    /// A complete WAV holding `pcm` (16-bit little-endian samples), its header written by hand:
    /// RIFF/fmt/data, nothing else — all whisper.cpp reads. Out-of-range values are clamped
    /// into what a header can say rather than trapping on a conversion.
    public static func wrap(pcm: Data, sampleRate: Int = 16000, channels: Int = 1) -> Data {
        let rate = min(max(sampleRate, 1_000), 384_000)
        let channelCount = min(max(channels, 1), 8)
        let body = pcm.prefix(Int(UInt32.max) - 36)
        var data = Data()
        func tag(_ string: String) { data.append(contentsOf: string.utf8) }
        func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        tag("RIFF"); u32(UInt32(36 + body.count)); tag("WAVE")
        tag("fmt "); u32(16); u16(1); u16(UInt16(channelCount))
        u32(UInt32(rate)); u32(UInt32(rate * channelCount * 2)); u16(UInt16(channelCount * 2)); u16(16)
        tag("data"); u32(UInt32(body.count))
        data.append(body)
        return data
    }

    private struct Format {
        var audioFormat: Int
        var channels: Int
        var sampleRate: Int
        var bitsPerSample: Int
    }

    /// A WAV's PCM (16-bit mono) and sample rate: walks its chunks to the `fmt ` one's
    /// format and the `data` one's bytes, converting and downmixing as the header note
    /// says. Nil when the data is not a WAV this shell can read exactly.
    public static func pcm(of wav: Data) -> (pcm: Data, sampleRate: Int)? {
        let bytes = [UInt8](wav)
        guard bytes.count >= 44 else { return nil }
        let riff = String(bytes: bytes[0..<4], encoding: .ascii)
        guard riff == "RIFF" || riff == "RF64",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else { return nil }
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt64 {
            UInt64(bytes[at]) | UInt64(bytes[at + 1]) << 8
                | UInt64(bytes[at + 2]) << 16 | UInt64(bytes[at + 3]) << 24
        }
        func u64(_ at: Int) -> UInt64 { u32(at) | u32(at + 4) << 32 }

        var format: Format?
        var dataRange: Range<Int>?
        var rf64DataSize: UInt64?
        var offset = 12
        while offset + 8 <= bytes.count {
            let name = String(bytes: bytes[offset..<offset + 4], encoding: .ascii) ?? ""
            var size = u32(offset + 4)
            let body = offset + 8
            if name == "ds64", size >= 28, body + 28 <= bytes.count {
                // RF64's real sizes: riff size, data size, sample count (each 64-bit).
                rf64DataSize = u64(body + 8)
            }
            if name == "data", size == 0xFFFF_FFFF, let rf64DataSize {
                size = rf64DataSize
            }
            guard size <= UInt64(bytes.count), body + Int(size) <= bytes.count else { return nil }
            let chunkSize = Int(size)
            switch name {
            case "fmt ":
                guard chunkSize >= 16 else { return nil }
                format = Format(audioFormat: u16(body), channels: u16(body + 2),
                                sampleRate: Int(u32(body + 4)), bitsPerSample: u16(body + 14))
            case "data":
                dataRange = body..<(body + chunkSize)
            default:
                break
            }
            let advance = chunkSize + (chunkSize % 2)
            guard advance >= 0, body + advance > offset else { return nil }
            offset = body + advance
            if format != nil, dataRange != nil { break }
        }
        guard let format, let dataRange,
              (1...8).contains(format.channels),
              (8_000...192_000).contains(format.sampleRate) else { return nil }
        let bytesPerSample: Int
        switch (format.audioFormat, format.bitsPerSample) {
        case (1, 8), (1, 16), (1, 24), (1, 32), (3, 32):
            bytesPerSample = format.bitsPerSample / 8
        default:
            return nil
        }
        let frameBytes = bytesPerSample * format.channels
        let frames = dataRange.count / frameBytes
        guard frames > 0 else { return nil }
        if format.audioFormat == 1, format.bitsPerSample == 16, format.channels == 1 {
            // Already the output format: hand the bytes over exactly, no rescaling.
            return (wav.subdata(in: dataRange.lowerBound..<(dataRange.lowerBound + frames * 2)),
                    format.sampleRate)
        }
        var mono = Data(capacity: frames * 2)
        for frame in 0..<frames {
            var sum = 0.0
            for channel in 0..<format.channels {
                let at = dataRange.lowerBound + frame * frameBytes + channel * bytesPerSample
                sum += sample(bytes, at: at, format: format)
            }
            let value = sum / Double(format.channels)
            let clamped = value.isFinite ? min(max(value, -1), 1) : 0
            let sample16 = Int16(clamped * 32_767)
            withUnsafeBytes(of: sample16.littleEndian) { mono.append(contentsOf: $0) }
        }
        return (mono, format.sampleRate)
    }

    /// One sample as a Double in -1…1, by the format's own encoding. A float NaN or
    /// infinity reads as silence here, never as a trap downstream.
    private static func sample(_ bytes: [UInt8], at: Int, format: Format) -> Double {
        switch (format.audioFormat, format.bitsPerSample) {
        case (1, 8):
            return (Double(bytes[at]) - 128) / 128
        case (1, 16):
            let value = Int16(bitPattern: UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8)
            return Double(value) / 32_768
        case (1, 24):
            var value = Int32(bytes[at]) | Int32(bytes[at + 1]) << 8 | Int32(bytes[at + 2]) << 16
            if value & 0x80_0000 != 0 { value -= 0x100_0000 }
            return Double(value) / 8_388_608
        case (1, 32):
            let bits = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
                | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
            return Double(Int32(bitPattern: bits)) / 2_147_483_648
        case (3, 32):
            let bits = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
                | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? min(max(value, -1), 1) : 0
        default:
            return 0
        }
    }

    /// The first `fraction` of a PCM buffer, cut on a sample boundary (whole 2-byte samples
    /// only). A fraction that isn't a number, or outside 0…1, is clamped, never a trap.
    public static func prefix(of pcm: Data, fraction: Double) -> Data {
        let clamped = fraction.isNaN ? 0 : min(max(fraction, 0), 1)
        let count = max(0, min(pcm.count, Int(Double(pcm.count) * clamped))) & ~1
        return pcm.prefix(count)
    }
}
