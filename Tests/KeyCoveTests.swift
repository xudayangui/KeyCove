import Foundation

@main
struct KeyCoveTestRunner {
    static var failures: [String] = []

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            failures.append("FAIL: \(message)")
        }
    }

    static func main() {
        testCryptoEncryptDecryptAndTamper()
        testTOTPRFC6238Vectors()
        testOTPAuthURIAndBase32()
        testBrowserCSVImportAndDedup()
        testPlainTextImportFormats()
        testPasswordGenerator()
        testBatchItemPatch()
        testCryptoMalformedEnvelopeAndAAD()
        testImportEdgeCases()
        testTOTPPercentEncodingEdge()
        testUnlockTOTPAndRecoveryCodes()
        testPDFExportGeneration()
        testWalletMnemonicParsingAndPDF()
        testWalletBatchGuardAndCSVWhitespace()

        if failures.isEmpty {
            print("ALL KeyCove unit tests passed (14 suites).")
        } else {
            for f in failures {
                print(f)
            }
            exit(1)
        }
    }

    // 1. 加密/解密/错密码/篡改检测
    static func testCryptoEncryptDecryptAndTamper() {
        let item = VaultItem(
            title: "GitHub",
            url: "https://github.com",
            username: "dev@example.com",
            password: "S3cur3!Password",
            notes: "主力账号",
            totp: TOTPConfig(secret: "JBSWY3DPEHPK3PXP", issuer: "GitHub", account: "dev@example.com")
        )
        let doc = VaultDocument(version: 1, items: [item])

        do {
            // 测试使用低迭代次数加速单测，生产默认 600_000
            let sealed = try CryptoEngine.seal(document: doc, masterPassword: "MyMasterPassword#2026", iterations: 10_000)
            let encoded = try CryptoEngine.encodeEnvelope(sealed.envelope)
            let decodedEnv = try CryptoEngine.decodeEnvelope(encoded)

            let opened = try CryptoEngine.open(envelope: decodedEnv, masterPassword: "MyMasterPassword#2026")
            expect(opened.document.items.count == 1, "解密后应包含 1 条记录")
            expect(opened.document.items[0].password == "S3cur3!Password", "解密密码应一致")
            expect(opened.document.items[0].totp?.secret == "JBSWY3DPEHPK3PXP", "解密 TOTP 密钥应一致")

            // 错密码必须失败
            do {
                _ = try CryptoEngine.open(envelope: decodedEnv, masterPassword: "WrongPassword")
                expect(false, "错误主密码不应解密成功")
            } catch {
                expect(true, "错误主密码已正确拦截")
            }

            // 篡改密文必须失败（AES-GCM Tag 校验）
            var tampered = decodedEnv
            if var bytes = Data(base64Encoded: tampered.ciphertext), !bytes.isEmpty {
                bytes[0] ^= 0xFF
                tampered.ciphertext = bytes.base64EncodedString()
            }
            do {
                _ = try CryptoEngine.open(envelope: tampered, key: sealed.key)
                expect(false, "篡改密文不应解密成功")
            } catch {
                expect(true, "篡改密文已正确拦截")
            }
        } catch {
            expect(false, "加解密测试抛出异常：\(error)")
        }
    }

    // 2. RFC 6238 官方测试向量（Secret = "12345678901234567890" -> Base32: GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ）
    static func testTOTPRFC6238Vectors() {
        let cfg = TOTPConfig(
            secret: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
            issuer: "RFC",
            account: "test",
            algorithm: .sha1,
            digits: 8,
            period: 30
        )
        do {
            // t = 59 -> 94287082
            let snap1 = try TOTPGenerator.generate(config: cfg, at: Date(timeIntervalSince1970: 59))
            expect(snap1.rawCode == "94287082", "RFC 6238 t=59 期望 94287082，实际 \(snap1.rawCode)")

            // t = 1111111109 -> 07081804
            let snap2 = try TOTPGenerator.generate(config: cfg, at: Date(timeIntervalSince1970: 1111111109))
            expect(snap2.rawCode == "07081804", "RFC 6238 t=1111111109 期望 07081804，实际 \(snap2.rawCode)")

            // t = 1234567890 -> 89005924
            let snap3 = try TOTPGenerator.generate(config: cfg, at: Date(timeIntervalSince1970: 1234567890))
            expect(snap3.rawCode == "89005924", "RFC 6238 t=1234567890 期望 89005924，实际 \(snap3.rawCode)")
        } catch {
            expect(false, "TOTP RFC 测试异常：\(error)")
        }
    }

    // 3. otpauth:// URI 与 Base32 容错
    static func testOTPAuthURIAndBase32() {
        let uri = "otpauth://totp/Google:alice%40gmail.com?secret=jbsw%20y3dp-ehpk3pxp&issuer=Google&algorithm=SHA256&digits=6&period=30"
        do {
            let cfg = try TOTPGenerator.parseOTPAuthURI(uri)
            expect(cfg.issuer == "Google", "issuer 解析错误：\(cfg.issuer)")
            expect(cfg.account == "alice@gmail.com", "account 解析错误：\(cfg.account)")
            expect(cfg.secret == "JBSWY3DPEHPK3PXP", "secret 规范化错误：\(cfg.secret)")
            expect(cfg.algorithm == .sha256, "algorithm 解析错误")
            expect(cfg.digits == 6, "digits 解析错误")

            let rebuilt = TOTPGenerator.buildOTPAuthURI(for: cfg, fallbackTitle: "Google")
            let reparsed = try TOTPGenerator.parseOTPAuthURI(rebuilt)
            expect(reparsed.secret == cfg.secret, "URI 往返解析应保持 secret 一致")
        } catch {
            expect(false, "URI 解析测试失败：\(error)")
        }
    }

    // 4. 浏览器 CSV 导入与去重
    static func testBrowserCSVImportAndDedup() {
        let csv = """
        name,url,username,password,note,otpauth
        GitHub,https://github.com/login,alice@dev.io,"p@ss,word""1",工作仓库,otpauth://totp/GitHub:alice@dev.io?secret=JBSWY3DPEHPK3PXP
        Apple,https://appleid.apple.com,alice@icloud.com,ApplePass123,,
        """
        let existing: Set<String> = ["github.com|alice@dev.io"]
        let parsed = ImportParser.parseBrowserCSV(csv, existingFingerprints: existing)
        expect(parsed.count == 2, "CSV 应解析出 2 条，实际 \(parsed.count)")
        expect(parsed[0].isDuplicate == true, "GitHub 条目应标记为重复")
        expect(parsed[0].selected == false, "重复条目默认不勾选")
        expect(parsed[0].item.password == "p@ss,word\"1", "含逗号与双引号的密码应正确转义还原")
        expect(parsed[0].item.hasTOTP == true, "CSV 中的 otpauth 列应自动解析")
        expect(parsed[1].isDuplicate == false && parsed[1].selected == true, "非重复条目应默认勾选")
    }

    // 5. 多格式自由文本导入
    static func testPlainTextImportFormats() {
        let kvText = """
        网站：知乎
        网址：https://www.zhihu.com
        账号：13800138000
        密码：Zhihu#999
        备注：老账号

        网站: Cloudflare
        账号: ops@demo.com
        密码: Cf!Password
        验证器: JBSWY3DPEHPK3PXP
        """
        let kvParsed = ImportParser.parseText(kvText)
        expect(kvParsed.count == 2, "键值对文本应解析出 2 条，实际 \(kvParsed.count)")
        expect(kvParsed[0].item.title == "知乎" && kvParsed[0].item.password == "Zhihu#999", "第一段键值对解析错误")
        expect(kvParsed[1].item.hasTOTP == true, "第二段验证器字段应解析成功")

        let lineText = """
        # 注释行
        https://notion.so | user@a.com | Pass1234
        淘宝, buyer_01, Taobao888
        otpauth://totp/Discord:me@a.com?secret=JBSWY3DPEHPK3PXP
        """
        let lineParsed = ImportParser.parseText(lineText)
        expect(lineParsed.count == 3, "按行文本应解析出 3 条，实际 \(lineParsed.count)")
        expect(lineParsed[0].item.domainHost == "notion.so", "第 1 行网址识别错误")
        expect(lineParsed[1].item.title == "淘宝" && lineParsed[1].item.username == "buyer_01", "第 2 行逗号分隔解析错误")
        expect(lineParsed[2].item.category == .login && lineParsed[2].item.hasTOTP, "第 3 行 otpauth 应解析出 2FA 验证器")
    }

    // 6. 密码生成器
    static func testPasswordGenerator() {
        let opts = PasswordGeneratorOptions(
            length: 24,
            includeUppercase: true,
            includeLowercase: true,
            includeDigits: true,
            includeSymbols: true,
            excludeAmbiguous: true
        )
        let pwd = PasswordGenerator.generate(options: opts)
        expect(pwd.count == 24, "生成密码长度应为 24")
        expect(!pwd.contains("0") && !pwd.contains("O") && !pwd.contains("l") && !pwd.contains("I"), "不应包含易混淆字符")
        expect(PasswordGenerator.evaluateStrength(pwd) == .veryStrong, "24 位混合密码应评为极强")
    }

    // 7. 多选共同编辑（BatchItemPatch）
    static func testBatchItemPatch() {
        var item1 = VaultItem(
            title: "Server A",
            url: "https://a.example.com",
            username: "root",
            password: "OldPassword1",
            notes: "初始备注",
            category: .login,
            tags: ["旧标签", "保留"]
        )
        var item2 = VaultItem(
            title: "Server B",
            url: "https://b.example.com",
            username: "admin",
            password: "OldPassword2",
            notes: "",
            category: .login,
            tags: ["旧标签"]
        )

        let patch = BatchItemPatch(
            titleMode: .prepend,
            title: "[Prod] ",
            category: .license,
            favoriteAction: .favorite,
            addTags: ["生产环境", "保留"],
            removeTags: ["旧标签"],
            updateUsername: false,
            username: "should-not-apply",
            updateURL: false,
            url: "",
            updatePassword: true,
            password: "NewSharedPassword!99",
            notesMode: .append,
            notes: "2026 批次轮换"
        )
        expect(patch.hasChanges, "patch 应标记为有变更")

        patch.apply(to: &item1)
        patch.apply(to: &item2)

        expect(item1.title == "[Prod] Server A" && item2.title == "[Prod] Server B", "批量加标题前缀应生效，实际：\(item1.title)")
        expect(item1.category == .license && item2.category == .license, "批量分类修改应生效")
        expect(item1.isFavorite && item2.isFavorite, "批量收藏应生效")
        expect(item1.username == "root" && item2.username == "admin", "未勾选的账号字段不应被覆盖")
        expect(item1.tags == ["保留", "生产环境"], "item1 标签应去重追加并移除旧标签，实际：\(item1.tags)")
        expect(item2.tags == ["生产环境", "保留"], "item2 标签应正确更新，实际：\(item2.tags)")
        expect(item1.password == "NewSharedPassword!99" && item1.passwordHistory.first?.password == "OldPassword1", "批量改密码应保留旧密码历史")
        expect(item1.notes == "初始备注\n2026 批次轮换" && item2.notes == "2026 批次轮换", "批量追加备注应保留原备注")

        var replacePatch = BatchItemPatch(titleMode: .replace, title: "统一标题")
        replacePatch.apply(to: &item1)
        expect(item1.title == "统一标题", "统一替换标题应生效")
        replacePatch.titleMode = .append
        replacePatch.title = "-归档"
        replacePatch.apply(to: &item1)
        expect(item1.title == "统一标题-归档", "批量加标题后缀应生效")
    }

    // 8. 畸形信封校验 & 头部防篡改 AAD
    static func testCryptoMalformedEnvelopeAndAAD() {
        let doc = VaultDocument(version: 1, items: [VaultItem(title: "Test", password: "SecretPassword123!")])
        do {
            let sealed = try CryptoEngine.seal(document: doc, masterPassword: "StrongMaster#2026", iterations: 10_000)

            // 负迭代次数必须拦截而非崩溃
            var negEnv = sealed.envelope
            negEnv.iterations = -100
            do {
                _ = try CryptoEngine.open(envelope: negEnv, masterPassword: "StrongMaster#2026")
                expect(false, "负 iterations 应拒绝解密")
            } catch {
                expect(true, "负 iterations 已拦截")
            }

            // 超大迭代次数必须拦截
            var hugeEnv = sealed.envelope
            hugeEnv.iterations = 99_999_999
            do {
                _ = try CryptoEngine.open(envelope: hugeEnv, key: sealed.key)
                expect(false, "超大 iterations 应拒绝")
            } catch {
                expect(true, "超大 iterations 已拦截")
            }

            // 篡改信封头 iterations（AAD 绑定，使用同 key 也必须失败）
            var tamperedHeader = sealed.envelope
            tamperedHeader.iterations = 20_000
            do {
                _ = try CryptoEngine.open(envelope: tamperedHeader, key: sealed.key)
                expect(false, "篡改信封头部 iterations 不应通过校验")
            } catch {
                expect(true, "信封头部 AAD 防篡改生效")
            }

            // 非法 formatVersion 拦截
            var badVersion = sealed.envelope
            badVersion.formatVersion = 99
            do {
                _ = try CryptoEngine.open(envelope: badVersion, key: sealed.key)
                expect(false, "非法 formatVersion 应拒绝")
            } catch {
                expect(true, "非法 formatVersion 已拦截")
            }
        } catch {
            expect(false, "畸形信封测试异常：\(error)")
        }
    }

    // 9. 导入器异常边界（非引号双引号、批次内去重、otpauth 不泄漏进备注）
    static func testImportEdgeCases() {
        // 非引号字段含双引号不能吞掉后续行
        let weirdCSV = "name,url,username,password,user_notes\nSiteA,https://a.com,u1,ab\"cd,note1\nSiteB,https://b.com,u2,Pass2,note2\nSiteA,https://a.com,u1,ab\"cd,note1"
        let parsedCSV = ImportParser.parseBrowserCSV(weirdCSV)
        expect(parsedCSV.count == 3, "含未转义双引号的 CSV 应解析出 3 行，实际 \(parsedCSV.count)")
        expect(parsedCSV[0].item.password == "ab\"cd", "非引号字段中的双引号应保留，实际 \(parsedCSV[0].item.password)")
        expect(parsedCSV[1].item.title == "SiteB" && parsedCSV[1].item.username == "u2", "后续行不应被吞掉")
        expect(parsedCSV[2].isDuplicate == true && parsedCSV[2].selected == false, "同一 CSV 批次内重复项应自动标重")

        // 4 列以上末尾带 otpauth:// 不应泄漏进 notes
        let lineWithOTP = "MyApp | https://myapp.io | alice | Pass123 | 个人备注 | otpauth://totp/MyApp:alice?secret=JBSWY3DPEHPK3PXP"
        let parsedLine = ImportParser.parseText(lineWithOTP)
        expect(parsedLine.count == 1, "含 otpauth 的多列行应解析出 1 条")
        expect(parsedLine[0].item.hasTOTP == true, "应正确解析末尾 otpauth")
        expect(!parsedLine[0].item.notes.contains("otpauth://"), "otpauth 不应泄漏进备注，实际：\(parsedLine[0].item.notes)")
    }

    // 10. TOTP URI 二次解码边界（%25 字面量保留为 %）
    static func testTOTPPercentEncodingEdge() {
        let uri = "otpauth://totp/Acme:user%2520@demo.com?secret=JBSWY3DPEHPK3PXP&issuer=Acme"
        do {
            let cfg = try TOTPGenerator.parseOTPAuthURI(uri)
            expect(cfg.account == "user%20@demo.com", "不应二次 percent-decoding，期望 user%20@demo.com，实际 \(cfg.account)")
        } catch {
            expect(false, "URI 边界测试异常：\(error)")
        }
    }

    // 11. 解锁谷歌验证器（随机密钥、±30s 窗口校验、应急恢复码哈希）
    static func testUnlockTOTPAndRecoveryCodes() {
        do {
            let secret = try TOTPGenerator.generateRandomBase32Secret()
            expect(secret.count == 32, "20 字节 Base32 密钥长度应为 32，实际 \(secret.count)")

            let now = Date(timeIntervalSince1970: 1_700_000_000)
            let cfg = TOTPConfig(secret: secret)
            let currentSnap = try TOTPGenerator.generate(config: cfg, at: now)
            let prevSnap = try TOTPGenerator.generate(config: cfg, at: now.addingTimeInterval(-30))
            let farSnap = try TOTPGenerator.generate(config: cfg, at: now.addingTimeInterval(-120))

            expect(TOTPGenerator.verifyCode(currentSnap.rawCode, secret: secret, at: now), "当前周期 6 位验证码应通过")
            expect(TOTPGenerator.verifyCode(prevSnap.rawCode, secret: secret, at: now), "上一周期（-30s 容错）验证码应通过")
            expect(!TOTPGenerator.verifyCode(farSnap.rawCode, secret: secret, at: now), "过期 120s 的验证码应被拒绝")
            expect(!TOTPGenerator.verifyCode("000000", secret: secret, at: now) || currentSnap.rawCode == "000000", "错误验证码应被拒绝")

            let codes = try TOTPGenerator.generateRecoveryCodes(count: 6)
            expect(codes.count == 6, "应生成 6 个应急恢复码")
            let h1 = TOTPGenerator.hashRecoveryCode(codes[0])
            let h2 = TOTPGenerator.hashRecoveryCode(codes[0].lowercased().replacingOccurrences(of: "-", with: " "))
            expect(h1 == h2 && h1.count == 64, "恢复码哈希应忽略大小写/连字符差异且为 SHA-256")
        } catch {
            expect(false, "解锁 2FA 单测异常：\(error)")
        }
    }

    // 12. 纸质备份 PDF 生成测试
    static func testPDFExportGeneration() {
        let items = [
            VaultItem(title: "GitHub", url: "https://github.com", username: "dev@example.com", password: "Strong!Pass#2026", notes: "主力账号"),
            VaultItem(title: "Apple ID", url: "https://appleid.apple.com", username: "me@icloud.com", password: "Apple!9988"),
        ]
        do {
            let pdfData = try PDFExporter.generatePDFData(items: items)
            let header = String(data: pdfData.prefix(5), encoding: .ascii)
            expect(header == "%PDF-", "生成的 PDF 数据应以 %PDF- 开头，实际 \(header ?? "nil")")
            expect(pdfData.count > 1000, "生成的 PDF 体积应正常，实际 \(pdfData.count) 字节")
        } catch {
            expect(false, "PDF 导出测试异常：\(error)")
        }
    }

    // 13. 虚拟钱包助记词解析与 PDF 纸质备份测试
    static func testWalletMnemonicParsingAndPDF() {
        let rawInput = """
        1. Abandon  2. ability 3. able
        4) about, 5. above  6. absent
        7. absorb 8. abstract 9. absurd
        10. abuse 11. access 12. accident
        """
        let words = WalletMnemonicInfo.parseWords(from: rawInput)
        expect(words.count == 12, "应解析出 12 个助记词，实际 \(words.count)")
        expect(words.first == "abandon" && words.last == "accident", "首尾助记词应规范化为小写且去掉序号")

        let walletInfo = WalletMnemonicInfo(
            words: words,
            network: "ETH / MetaMask",
            address: "0x1234567890abcdef",
            passphrase: "my-secret-passphrase"
        )
        expect(walletInfo.isStandardWordCount, "12 词应判为标准助记词长度")

        let item = VaultItem(title: "主力冷钱包", category: .wallet, wallet: walletInfo)
        expect(item.hasWallet, "条目应标记为包含钱包助记词")

        do {
            let pdfData = try PDFExporter.generatePDFData(items: [item])
            let header = String(data: pdfData.prefix(5), encoding: .ascii)
            expect(header == "%PDF-" && pdfData.count > 1000, "钱包助记词应可正常生成 PDF 纸质备份")
        } catch {
            expect(false, "钱包助记词 PDF 导出异常：\(error)")
        }
    }

    // 14. 钱包批量编辑防误覆盖 & CSV 首尾空格密码保留
    static func testWalletBatchGuardAndCSVWhitespace() {
        let wallet = WalletMnemonicInfo(words: ["abandon", "ability", "able"], network: "ETH", address: "0xabc")
        var walletItem = VaultItem(title: "冷钱包", category: .wallet, wallet: wallet)
        var loginItem = VaultItem(title: "GitHub", username: "u1", password: "old", category: .login)

        let patch = BatchItemPatch(
            category: .wallet,
            addTags: ["核心"],
            updateUsername: true,
            username: "overwritten",
            updatePassword: true,
            password: "NewPass!123"
        )
        patch.apply(to: &walletItem)
        patch.apply(to: &loginItem)

        expect(walletItem.category == .wallet, "钱包条目分类不应被误改")
        expect(walletItem.password.isEmpty && walletItem.username.isEmpty, "批量改账号/密码应跳过钱包条目")
        expect(walletItem.tags == ["核心"], "钱包条目应仍支持批量加标签")
        expect(loginItem.category == .login, "普通条目不应被批量改为无助记词的钱包分类")
        expect(loginItem.password == "NewPass!123", "普通条目批量改密应生效")

        let csvWithSpaces = "name,url,username,password\nSite,https://s.com,alice,\"  pass with spaces  \""
        let parsed = ImportParser.parseBrowserCSV(csvWithSpaces)
        expect(parsed.count == 1 && parsed[0].item.password == "  pass with spaces  ", "CSV 密码首尾空格应原样保留，实际：[\(parsed.first?.item.password ?? "")]")
    }
}
