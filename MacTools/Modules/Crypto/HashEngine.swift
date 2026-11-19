import CryptoKit
import Foundation

/// 摘要：MD5 + SHA-1 / SHA-256 / SHA-512，四行同屏一次算完。
///
/// **为什么 MD5 是自己写的**：`CryptoKit` 没有 MD5；`CommonCrypto` 的 `CC_MD5`
/// 在 macOS 10.15 起标了弃用（每处调用都会产生一条告警，本项目要求零告警），
/// 而 `CCDigestCreate` 这类新 API 在 Swift 里根本没有暴露。算法本身是固定死的
/// RFC 1321，自己写 60 行反而最稳，还能用官方向量直接验证。
enum HashEngine {

    struct Result {
        var md5: String
        var sha1: String
        var sha256: String
        var sha512: String
    }

    static func hash(_ text: String, uppercase: Bool) -> Result {
        let data = Data(text.utf8)
        return Result(
            md5: hex(MD5.hash(data), uppercase: uppercase),
            sha1: hex(Array(Insecure.SHA1.hash(data: data)), uppercase: uppercase),
            sha256: hex(Array(SHA256.hash(data: data)), uppercase: uppercase),
            sha512: hex(Array(SHA512.hash(data: data)), uppercase: uppercase)
        )
    }

    static func hex(_ bytes: [UInt8], uppercase: Bool) -> String {
        let digits = uppercase ? "0123456789ABCDEF" : "0123456789abcdef"
        let table = Array(digits)
        var output = ""
        output.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            output.append(table[Int(byte >> 4)])
            output.append(table[Int(byte & 0x0F)])
        }
        return output
    }
}

// MARK: - MD5（RFC 1321）

enum MD5 {

    /// 每轮的左移位数。
    private static let shifts: [UInt32] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ]

    /// `K[i] = floor(2^32 × |sin(i + 1)|)`。写成常量而不是运行时算：
    /// 浮点求值在不同架构上可能差一个 ULP，差一位就整串哈希不对。
    private static let constants: [UInt32] = [
        0xD76A_A478, 0xE8C7_B756, 0x2420_70DB, 0xC1BD_CEEE,
        0xF57C_0FAF, 0x4787_C62A, 0xA830_4613, 0xFD46_9501,
        0x6980_98D8, 0x8B44_F7AF, 0xFFFF_5BB1, 0x895C_D7BE,
        0x6B90_1122, 0xFD98_7193, 0xA679_438E, 0x49B4_0821,
        0xF61E_2562, 0xC040_B340, 0x265E_5A51, 0xE9B6_C7AA,
        0xD62F_105D, 0x0244_1453, 0xD8A1_E681, 0xE7D3_FBC8,
        0x21E1_CDE6, 0xC337_07D6, 0xF4D5_0D87, 0x455A_14ED,
        0xA9E3_E905, 0xFCEF_A3F8, 0x676F_02D9, 0x8D2A_4C8A,
        0xFFFA_3942, 0x8771_F681, 0x6D9D_6122, 0xFDE5_380C,
        0xA4BE_EA44, 0x4BDE_CFA9, 0xF6BB_4B60, 0xBEBF_BC70,
        0x289B_7EC6, 0xEAA1_27FA, 0xD4EF_3085, 0x0488_1D05,
        0xD9D4_D039, 0xE6DB_99E5, 0x1FA2_7CF8, 0xC4AC_5665,
        0xF429_2244, 0x432A_FF97, 0xAB94_23A7, 0xFC93_A039,
        0x655B_59C3, 0x8F0C_CC92, 0xFFEF_F47D, 0x8584_5DD1,
        0x6FA8_7E4F, 0xFE2C_E6E0, 0xA301_4314, 0x4E08_11A1,
        0xF753_7E82, 0xBD3A_F235, 0x2AD7_D2BB, 0xEB86_D391,
    ]

    static func hash(_ data: Data) -> [UInt8] {
        var a0: UInt32 = 0x6745_2301
        var b0: UInt32 = 0xEFCD_AB89
        var c0: UInt32 = 0x98BA_DCFE
        var d0: UInt32 = 0x1032_5476

        var message = Array(data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 {
            message.append(0)
        }
        for index in 0..<8 {
            message.append(UInt8(truncatingIfNeeded: bitLength >> (8 * UInt64(index))))
        }

        var offset = 0
        while offset < message.count {
            var words = [UInt32](repeating: 0, count: 16)
            for index in 0..<16 {
                let base = offset + index * 4
                words[index] = UInt32(message[base])
                    | (UInt32(message[base + 1]) << 8)
                    | (UInt32(message[base + 2]) << 16)
                    | (UInt32(message[base + 3]) << 24)
            }

            var a = a0, b = b0, c = c0, d = d0

            for index in 0..<64 {
                let f: UInt32
                let g: Int
                switch index {
                case 0..<16:
                    f = (b & c) | (~b & d)
                    g = index
                case 16..<32:
                    f = (d & b) | (~d & c)
                    g = (5 * index + 1) % 16
                case 32..<48:
                    f = b ^ c ^ d
                    g = (3 * index + 5) % 16
                default:
                    f = c ^ (b | ~d)
                    g = (7 * index) % 16
                }

                let sum = a &+ f &+ constants[index] &+ words[g]
                let shift = shifts[index]
                let rotated = (sum << shift) | (sum >> (32 - shift))
                a = d
                d = c
                c = b
                b = b &+ rotated
            }

            a0 = a0 &+ a
            b0 = b0 &+ b
            c0 = c0 &+ c
            d0 = d0 &+ d
            offset += 64
        }

        var output: [UInt8] = []
        output.reserveCapacity(16)
        for word in [a0, b0, c0, d0] {
            output.append(UInt8(truncatingIfNeeded: word))
            output.append(UInt8(truncatingIfNeeded: word >> 8))
            output.append(UInt8(truncatingIfNeeded: word >> 16))
            output.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        return output
    }
}
