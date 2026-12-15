import XCTest
@testable import ShiTieCore

final class SecretScanTests: XCTestCase {
    /// 样本均为编造，拼接而成，避免被代码扫描误报。
    func testFindsSecrets() {
        let r = "a8Kd02LmQ9xZ7bVn4TyR6cWe1PsU3hJf5GoI"
        // [前缀, 其余部分]
        let parts: [[String]] = [
            ["sk-proj-", r], ["sk-ant-", "api03-", r], ["sk-", r], ["sk_", "live_", r], ["gh", "p_", r], ["github", "_pat_", r],
            ["AK", "IAIOSFODNN7EXAMPLE"], ["AI", "za", String(r.prefix(35))], ["xox", "b-123456789012-", r], ["LT", "AI5tAbcdefghijklmnop"],
            ["ey", "JhbGciOiJIUzI1NiJ9.ey", "JzdWIiOiIxMjM0In0.abc123"], ["-----BEGIN OPENSSH PRIVATE", " KEY-----\nabc"],
            ["密码：abcd1234"], ["wifi 密码是 hello-world"], ["password: hunter22"], ["OPENAI_API_KEY=abc123def"],
            ["\"token\": \"x1y2z3w4\""], ["Authorization: Bearer ", r], ["postgres://me:s3cret@db.local/app"], ["Xk9#mP2$vL"], [r],
            ["4111 1111 1111 1111"], ["11010519491231002X"],
            ["legal winner thank year wave sausage worth useful legal winner thank yellow"],
        ]
        let samples = parts.map { $0.joined() }
        for s in samples { XCTAssertTrue(SecretScan(s).found, s) }
    }

    func testLeavesOrdinaryContentAlone() {
        let samples = [
            "AI客户咨询简直是蓝海", "https://developer.apple.com/documentation/appkit/nspasteboard?x=1", "someone@example.com",
            "be28649f0c1d2e3f4a5b6c7d8e9f0a1b2c3d4e5f", "550e8400-e29b-41d4-a716-446655440000", "let password: String",
            "const token = getToken()", "function add(a, b) { return a + b; }", "/Users/me/Projects/App-2.0/file_01.txt",
            "0412 345 678", "2026-12-16 00:31:00", "1234567890123456", "NSPasteboardTypeFileURLReading", "iPhone 17 Pro Max 256GB",
            "忘记密码怎么办", "订单号 202612160031000123", "Screenshot 2026-12-16 at 1.02.03 AM.png",
        ]
        for s in samples { XCTAssertFalse(SecretScan(s).found, s) }
    }

    func testRedactsWholeValueAndWholeText() {
        let samples = ["password=abc123{TAIL", "password: \"abc123 x,(TAIL\"", "{'token':'abc123<TAIL'}", "postgres://me:p1@ss@TAIL@db.local/app",
                       "redis://:abcTAIL@h/0", String(repeating: "长", count: 300_000) + " password=abc123TAIL"]
        for s in samples {
            XCTAssertTrue(SecretScan(s).found)
            XCTAssertFalse(SecretScan(s).redacted.contains("TAIL"), String(s.suffix(60)))
        }
        XCTAssertTrue(SecretScan("postgres://me:s3cret@db.local/app").redacted.hasPrefix("postgres://me:••••••••"))
    }

    func testRedactsThroughEscapedAndChineseQuotes() {
        for s in ["{\"password\":\"abc123\\\" TAIL\"}", "{\"password\":\"abc123x\\\\\\\" TAIL\",\"b\":1}", "密码：“abcd1234 TAIL”"] {
            XCTAssertTrue(SecretScan(s).found, s)
            XCTAssertFalse(SecretScan(s).redacted.contains("TAIL"), SecretScan(s).redacted)
        }
        XCTAssertEqual(SecretScan("{\"password\":\"abc1234\",\"user\":\"bob\"}").redacted, "{\"password\":\"••••••••\",\"user\":\"bob\"}")
    }

    func testLengthNeverHidesASecret() {
        let long = String(repeating: "aB3d", count: 5000)
        let samples = [
            "ey" + "J\(long).ey" + "J\(long).TAIL", "S" + "G.\(long).\(long)TAIL", "postgres://\(long):\(long)TAIL@db/app",
            "password=abc123,\(long)TAIL", "\"password\":\"abc123 \(long)TAIL\"", "\"password\":\"abc123 \(long) TAIL",
            "secret=" + String(repeating: "x", count: 300) + "1TAIL",
        ]
        for s in samples {
            XCTAssertTrue(SecretScan(s).found, String(s.prefix(40)))
            XCTAssertFalse(SecretScan(s).redacted.contains("TAIL"), String(s.prefix(40)))
        }
    }

    func testSecretAfterHugeRunIsStillFound() {
        let jwt = "ey" + "JhbGciOiJIUzI1NiJ9.ey" + "JzdWIiOiIxMjM0In0.TAIL"
        for run in ["a", "a-", "a://b:", "a://b:" + String(repeating: "c", count: 900), "eyJaaaaaaaaaa-", "1 ", "密码"] {
            let filler = String(repeating: run, count: 1_000_000 / run.count)
            for secret in [" " + jwt, "\npassword=abc123TAIL", " postgres://me:abcTAIL@db/app"] {
                let scan = SecretScan(filler + secret)
                XCTAssertTrue(scan.found, run.prefix(20) + secret)
                XCTAssertFalse(scan.redacted.contains("TAIL"), run.prefix(20) + secret)
            }
        }
        XCTAssertTrue(SecretScan("a://b:" + String(repeating: "c", count: 1_000_000) + "@h").found)
    }

    func testTokensAfterHyphen() {
        let segment = String(repeating: "aB3d", count: 6)
        for s in ["x-ey" + "J\(segment).ey" + "J\(segment).TAIL", "x-S" + "G.\(segment).\(segment)TAIL"] {
            XCTAssertTrue(SecretScan(s).found)
            XCTAssertFalse(SecretScan(s).redacted.contains("TAIL"))
        }
    }

    func testWholePrivateKeyIsMasked() {
        let key = "-----BEGIN RSA PRIVATE" + " KEY-----\n" + String(repeating: "TAIL+/ab\n", count: 40_000) + "-----END RSA PRIVATE" + " KEY-----"
        let scan = SecretScan("前文\n" + key + "\n后文")
        XCTAssertEqual(scan.redacted, "前文\n••••••••后文")
        XCTAssertTrue(SecretScan(key).isSecretOnly)
    }

    func testAdjacentPrivateKeysAreAllMasked() {
        func key(_ body: String) -> String { "-----BEGIN PRIVATE" + " KEY-----\n\(body)\n-----END PRIVATE" + " KEY-----" }
        for separator in ["", " ", "\n", "\r\n"] {
            let scan = SecretScan(key("TAIL1") + separator + key("TAIL2") + separator + key("TAIL3"))
            XCTAssertFalse(scan.redacted.contains("TAIL"), separator.debugDescription)
            XCTAssertTrue(scan.isSecretOnly, separator.debugDescription)
        }
    }

    func testBareSegmentedTokensAreSecretOnly() {
        let part = String(repeating: "aB3d", count: 12)
        XCTAssertTrue(SecretScan("ey" + "JhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.ey" + "J\(part).\(part)").isSecretOnly)
        XCTAssertTrue(SecretScan("S" + "G.\(part).\(part)").isSecretOnly)
    }

    func testHostileTextDoesNotStall() {
        for unit in ["password=", "\"token\":\"a1b2c3d4", "eyJaaaaaaaaaa-", "a.", "a://b:", "SG.aaaaaaaaaaaaaaaaa",
                     "密码：“abcd ", "token=\\\"a1b2c3d4 ", ".eyJaaaaaaaaa",
                     "-----BEGIN PRIVATE" + " KEY----------END PRIVATE" + " KEY-----"] {
            let start = Date()
            _ = SecretScan(String(repeating: unit, count: 1_000_000 / unit.count))
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, unit)
        }
    }

    func testOneLineConfigIsNotSecretOnly() {
        XCTAssertFalse(SecretScan("password=abc123;" + String(repeating: "x=y;", count: 50)).isSecretOnly)
    }

    func testLargeTextIsScannedInReasonableTime() {
        let text = String(repeating: "const value = compute(index, 42); // 普通代码\n", count: 60_000)
        let start = Date()
        XCTAssertFalse(SecretScan(text).found)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    func testNoteContainingPasswordIsNotSecretOnly() {
        XCTAssertFalse(SecretScan("服务器资料\n地址 10.0.0.2\n用户 admin\n密码：Hunter2026\n备注：周五维护").isSecretOnly)
        XCTAssertTrue(SecretScan("OPENAI_API_KEY=abc123def").isSecretOnly)
        XCTAssertTrue(SecretScan("密码：abcd1234").isSecretOnly)
    }

    func testRedactsOnlyTheSecretInLongText() {
        let text = String(repeating: "说明文字。", count: 100) + "密码：abcd1234 谢谢"
        let scan = SecretScan(text)
        XCTAssertFalse(scan.redacted.contains("abcd1234"))
        XCTAssertTrue(scan.redacted.hasSuffix("密码：•••••••• 谢谢"))
        XCTAssertFalse(scan.isSecretOnly)
    }
}
