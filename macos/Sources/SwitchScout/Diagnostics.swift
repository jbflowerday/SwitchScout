import Foundation

struct PingResult: Codable, Identifiable {
    var id: String { label + target }
    let label: String
    let target: String
    var sent = 0
    var received = 0
    var lossPercent: Double = 100
    var min: Double?
    var avg: Double?
    var max: Double?
    var jitter: Double?
    var error: String?
    var ok: Bool { received > 0 }
}

struct PublicIPResult: Codable {
    var ipv4: String?
    var ipv6: String?
    var isp: String?
    var location: String?
}

struct SpeedtestResult: Codable {
    var downloadMbps: Double
    var uploadMbps: Double
    var idleLatencyMs: Double?
    var responsivenessRPM: Double?
    var server: String?
}

enum Diagnostics {
    // MARK: Ping

    static func ping(label: String, target: String, iface: String, count: Int = 5) async -> PingResult {
        let isV6 = target.contains(":")
        let tool = isV6 ? "/sbin/ping6" : "/sbin/ping"
        var args = ["-c", "\(count)", "-i", "0.2"]
        args += isV6 ? ["-B", iface] : ["-b", iface, "-t", "10"]
        args.append(target)
        let r = await Shell.run(tool, args, timeout: 20)

        var res = PingResult(label: label, target: target)
        for raw in r.stdout.split(separator: "\n") {
            let line = String(raw)
            if line.contains("packets transmitted") {
                let nums = line.split(separator: " ").compactMap { Double($0.replacingOccurrences(of: "%", with: "")) }
                if nums.count >= 3 { res.sent = Int(nums[0]); res.received = Int(nums[1]); res.lossPercent = nums[2] }
            }
            if line.contains("round-trip"), let eq = line.firstIndex(of: "=") {
                let vals = line[line.index(after: eq)...]
                    .replacingOccurrences(of: "ms", with: "")
                    .split(separator: "/").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if vals.count >= 4 { res.min = vals[0]; res.avg = vals[1]; res.max = vals[2]; res.jitter = vals[3] }
            }
        }
        if res.sent == 0 {
            let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            res.error = msg.isEmpty ? "No response" : msg.components(separatedBy: "\n").first
        }
        return res
    }

    // MARK: Public IP

    static func publicIP(iface: String) async -> PublicIPResult {
        async let v4 = Shell.run("/usr/bin/curl", ["-4", "-s", "-m", "8", "--interface", iface, "https://ipinfo.io/json"], timeout: 12)
        async let v6 = Shell.run("/usr/bin/curl", ["-6", "-s", "-m", "8", "--interface", iface, "https://api6.ipify.org"], timeout: 12)
        var res = PublicIPResult()
        if let data = await v4.stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            res.ipv4 = json["ip"] as? String
            res.isp = json["org"] as? String
            let loc = [json["city"], json["region"], json["country"]].compactMap { $0 as? String }
            if !loc.isEmpty { res.location = loc.joined(separator: ", ") }
        }
        if res.ipv4 == nil {
            let fallback = await Shell.run("/usr/bin/curl", ["-4", "-s", "-m", "8", "--interface", iface, "https://api.ipify.org"], timeout: 12)
            let ip = fallback.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ip.isEmpty, ip.count < 40 { res.ipv4 = ip }
        }
        let ip6 = await v6.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if ip6.contains(":"), ip6.count < 46 { res.ipv6 = ip6 }
        return res
    }

    // MARK: Speedtest (Apple networkQuality)

    static func speedtest(iface: String) async throws -> SpeedtestResult {
        let r = await Shell.run("/usr/bin/networkQuality", ["-c", "-I", iface], timeout: 90)
        guard let data = r.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dl = json["dl_throughput"] as? Double, let ul = json["ul_throughput"] as? Double else {
            let msg = (r.stderr + r.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "Speedtest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: msg.isEmpty ? "networkQuality returned no result" : String(msg.prefix(300))])
        }
        return SpeedtestResult(downloadMbps: dl / 1_000_000, uploadMbps: ul / 1_000_000,
                               idleLatencyMs: json["base_rtt"] as? Double,
                               responsivenessRPM: json["responsiveness"] as? Double,
                               server: json["test_endpoint"] as? String)
    }
}

// MARK: - DNS

struct DNSLookup: Codable, Hashable {
    var name: String
    var status: String            // NOERROR, NXDOMAIN, SERVFAIL, TIMEOUT…
    var timeMs: Int?
    var answers: [String] = []
    var ok: Bool { status == "NOERROR" && !answers.isEmpty }
}

struct DNSServerResult: Codable, Hashable, Identifiable {
    var id: String { server }
    var server: String
    var source: String            // "Configured", "DHCP", "Reference"
    var lookups: [DNSLookup] = []
    var allOK: Bool { !lookups.isEmpty && lookups.allSatisfy(\.ok) }
    var avgMs: Double? {
        let t = lookups.compactMap(\.timeMs)
        return t.isEmpty ? nil : Double(t.reduce(0, +)) / Double(t.count)
    }
}

extension Diagnostics {
    static let dnsTestNames = ["apple.com", "google.com", "microsoft.com"]

    static func dnsLookup(server: String, name: String, sourceIP: String?) async -> DNSLookup {
        var args = ["+time=2", "+tries=1", "@\(server)", name, "A"]
        if let sourceIP { args.insert(contentsOf: ["-b", sourceIP], at: 0) }
        let r = await Shell.run("/usr/bin/dig", args, timeout: 6)
        var res = DNSLookup(name: name, status: "TIMEOUT")
        for raw in r.stdout.split(separator: "\n") {
            let line = String(raw)
            if let range = line.range(of: "status: ") {
                res.status = String(line[range.upperBound...].prefix { $0 != "," })
            } else if line.hasPrefix(";; Query time:") {
                res.timeMs = Int(line.split(separator: " ").dropFirst(3).first ?? "")
            } else if !line.hasPrefix(";"), line.contains("\tIN\t"), let last = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last {
                let type = line.contains("\tCNAME\t") ? "CNAME " : ""
                res.answers.append(type + last)
            }
        }
        return res
    }

    /// Times lookups of a few public names (plus an optional custom name) against each server.
    static func dnsTest(servers: [(String, String)], customName: String?, sourceIP: String?) async -> [DNSServerResult] {
        let names = dnsTestNames + (customName.map { [$0] } ?? [])
        return await withTaskGroup(of: (Int, DNSServerResult).self) { group in
            for (i, (server, source)) in servers.enumerated() {
                group.addTask {
                    var r = DNSServerResult(server: server, source: source)
                    for n in names { r.lookups.append(await dnsLookup(server: server, name: n, sourceIP: server.contains(":") ? nil : sourceIP)) }
                    return (i, r)
                }
            }
            var out: [(Int, DNSServerResult)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}
