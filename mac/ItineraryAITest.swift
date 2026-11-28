import Foundation
import Security

@main
struct ItineraryAITest {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw Failure("缺少验证目录") }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try await verifyCredentialAndJobs(root)
        try verifyModel()
        try await verifyPublicSources()
        if ProcessInfo.processInfo.environment["GAO_VERIFY_PUBLIC_FETCH"] == "1" {
            let source = try await PublicSourceFetcher().fetch("https://example.com/")
            try check(source.mime == "text/html" && source.text?.contains("Example Domain") == true, "真实公开 HTTPS 单跳")
        }
        print("通过 Mac 原生行程 AI 测试，包括钥匙串、分段确认、三个来源、隔离网络故障与取消、固定公开地址和草稿校验。")
    }

    private static func verifyCredentialAndJobs(_ root: URL) async throws {
        let keychainURL = root.appendingPathComponent("AI-Fixture.keychain")
        let password = Data(UUID().uuidString.utf8)
        var keychain: SecKeychain?
        let created = keychainURL.path.withCString { path in
            password.withUnsafeBytes { secret in
                SecKeychainCreate(path, UInt32(secret.count), secret.baseAddress, false, nil, &keychain)
            }
        }
        guard created == errSecSuccess, let keychain else { throw Failure("无法创建临时钥匙串") }
        defer { SecKeychainDelete(keychain) }
        let profile = root.appendingPathComponent("first")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        let first = ItineraryAIKeyVault(directory: profile, keychain: keychain)
        let separate = ItineraryAIKeyVault(directory: root.appendingPathComponent("other"), keychain: keychain)
        let provider = FixtureProvider()
        let service = ItineraryAIService(vault: first, provider: { try await provider.respond($0, $1) })

        let beginning = try await service.status()
        try check(beginning["configured"] as? Bool == false && beginning["maskedKey"] as? String == "", "默认不含密钥")
        try await reject(.expired) { _ = try await service.extract(id: "without-preview") }
        try await reject(.unsupportedEndpoint) {
            _ = try await service.configure(endpoint: "https://example.com/", model: "gpt-fixture", vision: true, key: "sk-fixture-only")
        }
        let configured = try await service.configure(endpoint: AIConfiguration.endpoint, model: "gpt-fixture", vision: true, key: "sk-fixture-only")
        try check(configured["configured"] as? Bool == true && configured["maskedKey"] as? String == "••••••••"
                  && Set(configured.keys) == ["configured", "endpoint", "model", "vision", "maskedKey"], "桥不返回凭据")
        try check(try first.read().key == "sk-fixture-only" && separate.read().key == nil, "独立资料目录的钥匙串隔离")
        try check(try FileManager.default.contentsOfDirectory(atPath: profile.path).isEmpty, "行程资料未写入凭据")

        let text = "出票提醒 2026-06-02"
        let screenshot = "data:image/jpeg;base64,/9j//9k="
        let prepared = try await service.prepare(id: "retry-text", kind: "text", source: nil, text: text, images: [])
        try check(prepared["destination"] as? String == AIConfiguration.endpoint &&
                  (prepared["materials"] as? [JSON])?.first?["excerpt"] as? String == text, "预览显示将发送内容")
        let before = await provider.calls
        try check(before == 0, "预览阶段没有请求模型")
        try await reject(.apiUnavailable) { _ = try await service.extract(id: "retry-text") }
        let result = try await service.extract(id: "retry-text")
        try check((result["drafts"] as? [JSON])?.first?["title"] as? String == "合成航班", "网络失效后由用户重试")
        try await reject(.expired) { _ = try await service.extract(id: "retry-text") }

        for action in ["image", "video"] {
            let stage = try await service.prepare(id: action, kind: action, source: "/isolated/\(action).example",
                                                  text: action == "video" ? "局部字幕" : "", images: [screenshot])
            let items = stage["materials"] as? [JSON] ?? []
            try check(items.last?["previewThumb"] as? String == screenshot &&
                      items.count == (action == "video" ? 2 : 1), "视觉或字幕预览")
            let drafted = try await service.extract(id: action)
            try check((drafted["drafts"] as? [JSON])?.first?["source"] as? String == "\(action).example", "来源只保留文件名")
        }
        _ = try await service.prepare(id: "cancel-job", kind: "url", source: "https://example.com/book?token=fixture",
                                      text: "等待取消", images: [])
        let active = Task { try await service.extract(id: "cancel-job") }
        try await provider.waitUntilSleeping()
        let cancelled = try await service.cancel(id: "cancel-job")
        try check(cancelled["cancelled"] as? Bool == true, "取消正在进行的请求")
        try await reject(.cancelled) { _ = try await active.value }
        try await reject(.expired) { _ = try await service.extract(id: "cancel-job") }

        _ = try await service.configure(endpoint: nil, model: "text-fixture", vision: false, key: "")
        try check(try first.read().key == "sk-fixture-only", "空密钥输入保留系统凭据")
        try await reject(.needsVision) {
            _ = try await service.prepare(id: "text-only-fail", kind: "image", source: nil, text: "", images: [screenshot])
        }
        let captions = try await service.prepare(id: "text-only", kind: "video", source: "caption.mov",
                                                 text: "视频字幕", images: [screenshot])
        let captionMaterials = captions["materials"] as? [JSON]
        try check(captionMaterials?.count == 1 && captionMaterials?.first?["kind"] as? String == "text" &&
                  captionMaterials?.first?["excerpt"] as? String == "视频字幕" &&
                  captionMaterials?.first?["previewThumb"] == nil && (captions["warnings"] as? [String])?.isEmpty == false,
                  "文字模型仅准备字幕")
        _ = try await service.extract(id: "text-only")
        _ = try await service.prepare(id: "clear-job", kind: "text", source: nil, text: "清除前的草稿", images: [])
        _ = try await service.clear()
        try check(try first.read().key == nil, "清除之后钥匙串没有密钥")
        try await reject(.expired) { _ = try await service.extract(id: "clear-job") }
    }

    private static func verifyModel() throws {
        let input = try ItineraryAIInput(kind: "url", source: "https://example.com/booking?secret=token#summary",
                                          text: "正规订单段落", images: [], vision: true)
        try check(input.source == "https://example.com/booking", "保存来源不包含查询或定位")
        let request = try OpenAIItineraries.request(input, settings: AIConfiguration(model: "gpt-fixture", vision: true, key: "sk-test-only"))
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? JSON
        try check(request.httpMethod == "POST" && request.url?.absoluteString == AIConfiguration.endpoint &&
                  request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-only" &&
                  body?["tools"] == nil && body?["store"] as? Bool == false &&
                  request.httpBody?.range(of: Data("sk-test-only".utf8)) == nil, "固定 HTTPS、凭据仅在授权头和禁止模型工具")

        let reply = try completion(#"{"drafts":[{"title":"合成航班","kind":"transit","date":"2028-02-29","endDate":"2030-02-29","startTime":"23:05","endTime":"26:24","zone":"Asia/Shanghai","endZone":"Invalid/Zone","origin":"上海","destination":"东京","confirmation":"AB123"}]}"#)
        let decoded = try OpenAIItineraries.decode(reply, source: input.source)
        guard let row = decoded.drafts.first else { throw Failure("有效行程没有生成") }
        try check(row["date"] == "2028-02-29" && row["endDate"] == "" && row["startTime"] == "23:05" && row["endTime"] == "" &&
                  row["zone"] == "Asia/Shanghai" && row["endZone"] == "" && row["checkIn"] == "" &&
                  row["source"] == input.source && decoded.warnings.count == 3, "按结构校验日期、时间、时区和缺省值")
        do {
            _ = try OpenAIItineraries.decode(completion(#"{"drafts":[{"title":3}]}"#), source: "fixture")
            throw Failure("接受无效输出")
        } catch AIError.invalidDraft {}
    }

    private static func verifyPublicSources() async throws {
        for blocked in ["10.0.0.100", "100.64.0.7", "127.0.0.1", "169.254.169.254", "192.168.0.1",
                        "::1", "::ffff:127.0.0.1", "fe80::1", "fc00::1", "2002:7f00:1::"] {
            try check(PublicAddress.check(blocked) == nil, "内部和转换地址被拒绝")
        }
        for invalid in ["file:///tmp/private", "http://2130706433/", "https://localhost/", "https://example.com:8443/",
                        "https://example.com\\@127.0.0.1/", "https://user:password@example.com/"] {
            try await reject(.invalidSource) { _ = try PublicTarget(invalid) }
        }
        let fetcher = PublicSourceFetcher(resolver: { host, _ in
            host == "example.com" ? ["8.8.8.8"] : ["2606:4700::1111"]
        }, transfer: { target, address, _ in
            if target.host == "example.com" {
                try check(address.value == "8.8.8.8", "第一次请求固定在通过校验的地址")
                return SourceHTTPResponse(status: 302, headers: ["location": "https://example.net/booking.srt"], body: Data())
            }
            let invoked = PinnedCurl.arguments(target, address: address, seconds: 5)
            try check(invoked.first == "--disable" && invoked.contains("example.net:443:[2606:4700::1111]") &&
                      invoked.contains("--noproxy") && !invoked.contains("--location"), "重定向单独校验、固定连接和禁用代理")
            return SourceHTTPResponse(status: 200, headers: ["content-type": "application/x-subrip"],
                                      body: Data("1\n00:00:00,000 --> 00:00:03,000\n东京出发".utf8))
        })
        let caption = try await fetcher.fetch("https://example.com/")
        try check(caption.text?.contains("东京出发") == true, "读取公开字幕的内容")
        let mixed = PublicSourceFetcher(resolver: { _, _ in ["8.8.8.8", "127.0.0.1"] },
                                        transfer: { _, _, _ in throw Failure("混合解析不应发起连接") })
        try await reject(.invalidSource) { _ = try await mixed.fetch("https://example.com/") }
        let redirect = PublicSourceFetcher(resolver: { _, _ in ["8.8.8.8"] }, transfer: { _, _, _ in
            SourceHTTPResponse(status: 302, headers: ["location": "http://169.254.169.254/"], body: Data())
        })
        try await reject(.invalidSource) { _ = try await redirect.fetch("https://example.com/") }
        try await reject(.sourceTooLarge) {
            let target = try PublicTarget("https://example.com/video.mp4")
            _ = try SourceMedia(headers: ["content-type": "video/mp4", "content-length": String(SourceMedia.videoLimit + 1)], url: target.url)
        }
    }

    private static func completion(_ body: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop", "message": ["content": body]]]])
    }

    private static func reject(_ expected: AIError, _ operation: () async throws -> Void) async throws {
        do { try await operation() }
        catch let error as AIError where error == expected { return }
        throw Failure("缺少预期错误：\(String(describing: expected))")
    }

    private static func check(_ value: @autoclosure () throws -> Bool, _ reason: String) throws {
        guard try value() else { throw Failure(reason) }
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

private actor FixtureProvider {
    var calls = 0
    private var sleeping = false

    func respond(_ input: ItineraryAIInput, _ settings: AIConfiguration) async throws -> ItineraryAIResult {
        calls += 1
        if calls == 1 { throw AIError.apiUnavailable }
        if !settings.vision {
            let request = try OpenAIItineraries.request(input, settings: settings)
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? JSON
            let messages = body?["messages"] as? [JSON]
            let parts = messages?.last?["content"] as? [JSON]
            guard input.images.isEmpty, parts?.count == 1, parts?.first?["type"] as? String == "text",
                  parts?.first?["text"] as? String == "视频字幕", parts?.first?["image_url"] == nil else {
                throw ItineraryAITest.Failure("文字模型的实际请求把视频帧带入了模型")
            }
        }
        if input.text == "等待取消" {
            sleeping = true
            try await Task.sleep(nanoseconds: 10_000_000_000)
        }
        return ItineraryAIResult(drafts: [["title": "合成航班", "source": input.source]], warnings: [])
    }

    func waitUntilSleeping() async throws {
        for _ in 0..<200 {
            if sleeping { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw ItineraryAITest.Failure("请求没有进入可取消状态")
    }
}
