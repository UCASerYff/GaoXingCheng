import CoreFoundation
import Darwin
import Foundation

struct PublicSource: Sendable {
    let url: String
    let mime: String
    var text: String? = nil
    var base64: String? = nil

    var bridgeValue: [String: String] {
        var result = ["url": url, "mime": mime]
        if let text { result["text"] = text }
        if let base64 { result["base64"] = base64 }
        return result
    }
}

struct PublicAddress: Equatable, Sendable {
    let value: String
    let isIPv6: Bool

    var curlValue: String { isIPv6 ? "[\(value)]" : value }

    static func check(_ value: String) -> PublicAddress? {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, value, &ipv4) == 1 {
            let number = UInt32(bigEndian: ipv4.s_addr)
            let reserved: [(UInt32, Int)] = [
                (0x00000000, 8), (0x0a000000, 8), (0x64400000, 10), (0x7f000000, 8),
                (0xa9fe0000, 16), (0xac100000, 12), (0xc0000000, 24), (0xc0000200, 24),
                (0xc0586300, 24), (0xc0a80000, 16), (0xc6120000, 15), (0xc6336400, 24),
                (0xcb007100, 24), (0xe0000000, 3),
                (0xa83f8110, 32)
            ]
            guard !reserved.contains(where: { network, bits in
                number >> (32 - bits) == network >> (32 - bits)
            }) else { return nil }
            return PublicAddress(value: value, isIPv6: false)
        }
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, value, &ipv6) == 1 else { return nil }
        let octets = withUnsafeBytes(of: ipv6) { Array($0) }
        guard octets.count == 16, octets[0] & 0xe0 == 0x20,
              !(octets[0] == 0x20 && octets[1] == 0x01 && octets[2] < 2),
              !(Array(octets.prefix(4)) == [0x20, 0x01, 0x0d, 0xb8]),
              !(Array(octets.prefix(2)) == [0x20, 0x02]),
              !(Array(octets.prefix(2)) == [0x3f, 0xff] && octets[2] < 16) else {
            return nil
        }
        return PublicAddress(value: value, isIPv6: true)
    }
}

struct PublicTarget: Sendable {
    let url: URL
    let host: String
    let port: Int
    let literal: PublicAddress?

    init(_ input: String, relativeTo base: URL? = nil) throws {
        guard !input.isEmpty, input.utf8.count <= 4096,
              input.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }),
              !input.contains("\\"),
              let absolute = URL(string: input, relativeTo: base)?.absoluteURL,
              var components = URLComponents(url: absolute, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              components.user == nil, components.password == nil,
              let encodedHost = components.percentEncodedHost?.lowercased(), !encodedHost.isEmpty,
              !encodedHost.contains("%") else { throw AIError.invalidSource }
        let name = encodedHost.hasPrefix("[") && encodedHost.hasSuffix("]") ? String(encodedHost.dropFirst().dropLast()) : encodedHost
        let address = PublicAddress.check(name)
        if address == nil {
            guard Self.validDNSName(name) else { throw AIError.invalidSource }
            components.host = name
        }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = components.port ?? defaultPort
        guard port == defaultPort else { throw AIError.invalidSource }
        components.scheme = scheme
        components.port = port == defaultPort ? nil : port
        components.fragment = nil
        guard let url = components.url, url.absoluteString.utf8.count <= 4096 else { throw AIError.invalidSource }
        self.url = url
        self.host = name
        self.port = port
        literal = address
    }

    private static func validDNSName(_ name: String) -> Bool {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        let privateSuffixes = ["local", "localhost", "localdomain", "internal", "lan", "test", "invalid", "example", "onion", "arpa", "home", "corp"]
        guard name.utf8.count <= 253, labels.count >= 2,
              let suffix = labels.last, !privateSuffixes.contains(String(suffix)),
              suffix.utf8.first.map({ (97...122).contains($0) }) == true else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }
}

struct SourceHTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

struct PublicSourceFetcher: Sendable {
    typealias Resolver = @Sendable (String, Double) async throws -> [String]
    typealias Transfer = @Sendable (PublicTarget, PublicAddress, Double) async throws -> SourceHTTPResponse

    private let resolver: Resolver
    private let transfer: Transfer

    init() {
        resolver = { try await PublicResolver.resolve($0, seconds: $1) }
        transfer = { try await PinnedCurl.transfer($0, address: $1, seconds: $2) }
    }

    init(resolver: @escaping Resolver, transfer: @escaping Transfer) {
        self.resolver = resolver
        self.transfer = transfer
    }

    func fetch(_ input: String) async throws -> PublicSource {
        var target = try PublicTarget(input.trimmingCharacters(in: CharacterSet(charactersIn: " ")))
        var visited = Set<String>()
        let expiry = ProcessInfo.processInfo.systemUptime + 45
        for hop in 0..<5 {
            try Task.checkCancellation()
            guard visited.insert(target.url.absoluteString).inserted else { throw AIError.invalidSource }
            let address: PublicAddress
            if let literal = target.literal {
                address = literal
            } else {
                let candidates = try await resolver(target.host, min(7, try Self.remaining(expiry)))
                let valid = candidates.compactMap(PublicAddress.check)
                guard !valid.isEmpty, valid.count == candidates.count,
                      let chosen = valid.first(where: { !$0.isIPv6 }) ?? valid.first else { throw AIError.invalidSource }
                address = chosen
            }
            try Task.checkCancellation()
            let response = try await transfer(target, address, try Self.remaining(expiry))
            try Task.checkCancellation()
            if [301, 302, 303, 307, 308].contains(response.status) {
                guard hop < 4, let location = response.headers["location"] else { throw AIError.invalidSource }
                target = try PublicTarget(location, relativeTo: target.url)
                continue
            }
            guard response.status == 200 else { throw AIError.unavailableSource }
            let media = try SourceMedia(headers: response.headers, url: target.url)
            return try media.decode(response.body, url: target.url)
        }
        throw AIError.invalidSource
    }

    private static func remaining(_ expiry: Double) throws -> Double {
        let remaining = expiry - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw AIError.sourceTimeout }
        return remaining
    }
}

private enum PublicResolver {
    private static let queue = DispatchQueue(label: "com.gaoseries.GaoXingCheng.source-dns")

    static func resolve(_ host: String, seconds: Double) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            let pending = Lookup(continuation)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                pending.complete(.failure(AIError.sourceTimeout))
            }
            queue.async {
                guard pending.isPending else { return }
                pending.complete(Result { try addresses(host) })
            }
        }
    }

    private static func addresses(_ host: String) throws -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            throw AIError.unavailableSource
        }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let row = cursor?.pointee {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(row.ai_addr, row.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else {
                throw AIError.invalidSource
            }
            let address = String(cString: buffer)
            if !addresses.contains(address) { addresses.append(address) }
            guard addresses.count <= 32 else { throw AIError.invalidSource }
            cursor = row.ai_next
        }
        return addresses
    }

    private final class Lookup: @unchecked Sendable {
        private let lock = NSLock()
        private var reply: CheckedContinuation<[String], Error>?

        init(_ reply: CheckedContinuation<[String], Error>) { self.reply = reply }

        var isPending: Bool {
            lock.lock()
            defer { lock.unlock() }
            return reply != nil
        }

        func complete(_ result: Result<[String], Error>) {
            lock.lock()
            let continuation = reply
            reply = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }
}

struct SourceMedia {
    private static let textLimit = 2 * 1024 * 1024
    private static let imageLimit = 4 * 1024 * 1024
    static let videoLimit = 30 * 1024 * 1024
    let mime: String
    let limit: Int
    private let charset: String?

    init(headers: [String: String], url: URL) throws {
        let declared = (headers["content-type"] ?? "").split(separator: ";")
        let type = declared.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        charset = declared.dropFirst().map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .first(where: { $0.hasPrefix("charset=") })
            .map { String($0.dropFirst(8)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
        switch type {
        case "text/html", "application/xhtml+xml": mime = "text/html"; limit = Self.textLimit
        case "text/plain", "text/vtt": mime = type; limit = Self.textLimit
        case "application/x-subrip", "application/srt", "text/srt", "text/x-srt":
            mime = "application/x-subrip"; limit = Self.textLimit
        case "image/jpeg", "image/png", "image/webp": mime = type; limit = Self.imageLimit
        case "video/mp4", "video/webm", "video/quicktime": mime = type; limit = Self.videoLimit
        case "", "application/octet-stream":
            switch url.pathExtension.lowercased() {
            case "vtt": mime = "text/vtt"; limit = Self.textLimit
            case "srt": mime = "application/x-subrip"; limit = Self.textLimit
            case "jpg", "jpeg": mime = "image/jpeg"; limit = Self.imageLimit
            case "png": mime = "image/png"; limit = Self.imageLimit
            case "webp": mime = "image/webp"; limit = Self.imageLimit
            case "mp4": mime = "video/mp4"; limit = Self.videoLimit
            case "webm": mime = "video/webm"; limit = Self.videoLimit
            case "mov": mime = "video/quicktime"; limit = Self.videoLimit
            default: throw AIError.unsupportedSource
            }
        default: throw AIError.unsupportedSource
        }
        if let rawLength = headers["content-length"] {
            guard let size = Int(rawLength), size >= 0 else { throw AIError.unavailableSource }
            guard size <= limit else { throw AIError.sourceTooLarge }
        }
    }

    func decode(_ bytes: Data, url: URL) throws -> PublicSource {
        guard !bytes.isEmpty else { throw AIError.unavailableSource }
        guard bytes.count <= limit else { throw AIError.sourceTooLarge }
        if mime.hasPrefix("text/") || mime == "application/x-subrip" {
            guard let text = decodeText(bytes), !text.contains("\0") else { throw AIError.unsupportedSource }
            return PublicSource(url: url.absoluteString, mime: mime, text: text)
        }
        guard validSignature(bytes) else { throw AIError.unsupportedSource }
        return PublicSource(url: url.absoluteString, mime: mime, base64: bytes.base64EncodedString())
    }

    private func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            return String(data: data, encoding: .utf16)
        }
        let legacy: [String: String] = [
            "gbk": "GB18030", "gb18030": "GB18030", "gb2312": "GB18030", "big5": "Big5",
            "windows-1252": "windows-1252", "cp1252": "windows-1252",
            "iso-8859-1": "ISO-8859-1", "latin1": "ISO-8859-1"
        ]
        if let charset, let label = legacy[charset] {
            let encoding = CFStringConvertIANACharSetNameToEncoding(label as CFString)
            if encoding != kCFStringEncodingInvalidId {
                return String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
            }
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    private func validSignature(_ data: Data) -> Bool {
        switch mime {
        case "image/jpeg": return data.starts(with: [0xff, 0xd8, 0xff])
        case "image/png": return data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        case "image/webp": return data.starts(with: Data("RIFF".utf8)) && data.dropFirst(8).starts(with: Data("WEBP".utf8))
        case "video/mp4": return data.dropFirst(4).starts(with: Data("ftyp".utf8))
        case "video/quicktime":
            return data.count >= 12 && ["ftyp", "wide", "free", "moov", "mdat"].contains { marker in
                data.dropFirst(4).starts(with: Data(marker.utf8))
            }
        case "video/webm":
            return data.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) && data.prefix(4096).range(of: Data([0x42, 0x82, 0x84, 0x77, 0x65, 0x62, 0x6d])) != nil
        default: return false
        }
    }
}

enum PinnedCurl {
    private static let active = Processes()

    static func stopAll() { active.stopAll() }

    static func arguments(_ target: PublicTarget, address: PublicAddress, seconds: Double) -> [String] {
        let duration = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0.001, seconds))
        var options = [
            "--disable", "--silent", "--dump-header", "/dev/stderr", "--no-buffer", "--globoff", "--http1.1",
            "--proto", "=http,https", "--proto-redir", "=http,https", "--max-redirs", "0",
            "--proxy", "", "--noproxy", "*", "--connect-timeout", "5", "--max-time", duration,
            "--max-filesize", String(SourceMedia.videoLimit), "--compressed", "--header", "Accept: */*",
            "--user-agent", "GaoXingCheng", "--url", target.url.absoluteString
        ]
        if target.literal == nil { options += ["--resolve", "\(target.host):\(target.port):\(address.curlValue)"] }
        return options
    }

    static func transfer(_ target: PublicTarget, address: PublicAddress, seconds: Double) async throws -> SourceHTTPResponse {
        let task = Task.detached(priority: .utility) {
            try collect(target, address: address, seconds: seconds)
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private static func collect(_ target: PublicTarget, address: PublicAddress, seconds: Double) throws -> SourceHTTPResponse {
        try Task.checkCancellation()
        let output = Pipe()
        let protocolHeaders = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments(target, address: address, seconds: seconds)
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = protocolHeaders
        do { try active.launch(process) } catch { throw AIError.unavailableSource }
        let stream = output.fileHandleForReading
        let metadata = protocolHeaders.fileHandleForReading
        defer {
            try? stream.close()
            try? metadata.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            active.remove(process)
        }
        var reader = SourceReader(url: target.url)
        let expiry = ProcessInfo.processInfo.systemUptime + seconds + 0.5
        var headerOpen = true
        var bodyOpen = true
        do {
            while headerOpen || bodyOpen {
                try Task.checkCancellation()
                let remaining = expiry - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { throw AIError.sourceTimeout }
                var descriptors = [
                    pollfd(fd: headerOpen ? metadata.fileDescriptor : -1, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: bodyOpen && reader.hasHeaders ? stream.fileDescriptor : -1, events: Int16(POLLIN), revents: 0)
                ]
                let result = poll(&descriptors, 2, Int32(min(250, ceil(remaining * 1000))))
                if result == 0 || (result < 0 && errno == EINTR) { continue }
                guard result > 0 else { throw AIError.unavailableSource }
                if descriptors[0].revents != 0 {
                    if let chunk = try metadata.read(upToCount: 16 * 1024), !chunk.isEmpty {
                        if try reader.appendHeaders(chunk) { return try reader.final() }
                    } else {
                        headerOpen = false
                        if !reader.hasHeaders { break }
                    }
                }
                if descriptors[1].revents != 0 {
                    if let chunk = try stream.read(upToCount: 16 * 1024), !chunk.isEmpty {
                        try reader.appendBody(chunk)
                    } else {
                        bodyOpen = false
                    }
                }
            }
        } catch let error as AIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AIError.unavailableSource
        }
        process.waitUntilExit()
        switch process.terminationStatus {
        case 0: return try reader.final()
        case 28: throw AIError.sourceTimeout
        case 63: throw AIError.sourceTooLarge
        default: throw AIError.unavailableSource
        }
    }

    private final class Processes: @unchecked Sendable {
        private let lock = NSLock()
        private var running: [ObjectIdentifier: Process] = [:]
        private var stopping = false

        func launch(_ process: Process) throws {
            lock.lock()
            defer { lock.unlock() }
            guard !stopping else { throw AIError.unavailableSource }
            try process.run()
            running[ObjectIdentifier(process)] = process
        }

        func remove(_ process: Process) {
            lock.lock()
            running.removeValue(forKey: ObjectIdentifier(process))
            lock.unlock()
        }

        func stopAll() {
            lock.lock()
            stopping = true
            for process in running.values where process.isRunning { process.terminate() }
            lock.unlock()
        }
    }
}

struct SourceReader {
    let url: URL
    private static let delimiter = Data([13, 10, 13, 10])
    private static let headerLimit = 64 * 1024
    private var pending = Data()
    private var body = Data()
    private var status: Int?
    private var headers: [String: String] = [:]
    private var headerBytes = 0
    private var bodyLimit = 0

    init(url: URL) { self.url = url }

    var hasHeaders: Bool { status != nil }

    mutating func appendHeaders(_ chunk: Data) throws -> Bool {
        headerBytes += chunk.count
        guard headerBytes <= Self.headerLimit else { throw AIError.unavailableSource }
        guard status == nil else { return false }
        pending.append(chunk)
        while let boundary = pending.range(of: Self.delimiter) {
            let parsed = try parseHeader(Data(pending[..<boundary.lowerBound]))
            pending.removeSubrange(..<boundary.upperBound)
            if (100...199).contains(parsed.status) {
                guard parsed.status != 101 else { throw AIError.unavailableSource }
                continue
            }
            status = parsed.status
            headers = parsed.headers
            pending.removeAll()
            if parsed.status != 200 { return true }
            bodyLimit = try SourceMedia(headers: headers, url: url).limit
            return false
        }
        return false
    }

    func final() throws -> SourceHTTPResponse {
        guard let status else { throw AIError.unavailableSource }
        return SourceHTTPResponse(status: status, headers: headers, body: body)
    }

    mutating func appendBody(_ incoming: Data) throws {
        guard status == 200 else { throw AIError.unavailableSource }
        guard incoming.count <= bodyLimit - body.count else { throw AIError.sourceTooLarge }
        body.append(incoming)
    }

    private func parseHeader(_ bytes: Data) throws -> (status: Int, headers: [String: String]) {
        guard let text = String(data: bytes, encoding: .isoLatin1) else { throw AIError.unavailableSource }
        let lines = text.components(separatedBy: "\r\n")
        let statusLine = lines.first?.split(separator: " ") ?? []
        guard statusLine.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(String(statusLine[0])),
              statusLine[1].count == 3, let code = Int(statusLine[1]), (100...599).contains(code) else {
            throw AIError.unavailableSource
        }
        var retained: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false else { throw AIError.unavailableSource }
            let name = line[..<colon].lowercased()
            guard ["content-type", "content-length", "location"].contains(name) else { continue }
            guard retained[name] == nil else { throw AIError.unavailableSource }
            retained[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (code, retained)
    }
}
