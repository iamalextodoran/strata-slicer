import Foundation

/// What a connected printer is doing.
public struct PrintStatus: Sendable, Equatable {
    public enum State: String, Sendable { case offline, idle, busy, printing, paused, finished, failed }
    public struct Heat: Sendable, Equatable { public var now: Double, target: Double }
    public var state = State.idle
    /// The printer's own words, when something is wrong.
    public var note: String?
    public var file: String?
    /// 0 to 1
    public var progress: Double?
    /// Seconds.
    public var elapsed: Double?
    public var left: Double?
    public var layer: Int?
    public var layers: Int?
    public var nozzles: [Heat] = []
    public var bed: Heat?
    public var chamber: Heat?
    public init() {}
    public var isActive: Bool { state == .printing || state == .paused }
}

extension PrintSender {
    public func status() async throws -> PrintStatus {
        var s = PrintStatus()
        func n(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func heat(_ o: Any?, _ now: String = "temperature", _ target: String = "target") -> PrintStatus.Heat? { let o = o as? [String: Any]; return n(o?[now]).map { .init(now: $0, target: n(o?[target]) ?? 0) } }
        func fraction(_ v: Double?) -> Double? { v.map { min(max($0, 0), 1) } }
        func text(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch server.kind {
        case .octoPrint:
            // the job first: it answers even when no printer is plugged in
            let o = try await json("/api/job"), job = o["job"] as? [String: Any], p = o["progress"] as? [String: Any], said = o["state"] as? String ?? ""
            s.file = text((job?["file"] as? [String: Any])?["name"])
            s.progress = fraction(n(p?["completion"]).map { $0 / 100 }); s.elapsed = n(p?["printTime"]); s.left = n(p?["printTimeLeft"])
            let t = said.lowercased()
            s.state = t.hasPrefix("printing") ? .printing : t.hasPrefix("paus") ? .paused : t.hasPrefix("operational") ? ((s.progress ?? 0) >= 1 ? .finished : .idle)
                : t.contains("error") ? .failed : t.hasPrefix("offline") || t.hasPrefix("closed") ? .offline : .busy
            if s.state == .failed { s.note = said }
            if s.state == .offline { s.note = "OctoPrint isn't connected to the printer."; return s }
            if let all = (try? await json("/api/printer?exclude=state,sd"))?["temperature"] as? [String: Any] {
                s.nozzles = (0..<16).compactMap { heat(all["tool\($0)"], "actual") }; s.bed = heat(all["bed"], "actual"); s.chamber = heat(all["chamber"], "actual")
            }
        case .moonraker:
            let heads = ["extruder"] + (1..<8).map { "extruder\($0)" }
            guard let all = (try await json("/printer/objects/query?print_stats&virtual_sdcard&heater_bed&" + heads.joined(separator: "&"))["result"] as? [String: Any])?["status"] as? [String: Any] else { throw Refusal("\(server.title) isn't ready.") }
            let p = all["print_stats"] as? [String: Any], info = p?["info"] as? [String: Any]
            s.state = switch p?["state"] as? String { case "printing": .printing; case "paused": .paused; case "complete": .finished; case "error": .failed; default: .idle }
            s.note = text(p?["message"]); s.file = text(p?["filename"]); s.elapsed = n(p?["print_duration"])
            s.progress = fraction(n((all["virtual_sdcard"] as? [String: Any])?["progress"])); if s.state == .finished { s.progress = 1 }
            // Klipper doesn't say how long is left: as fast as so far
            if let f = s.progress, let e = s.elapsed, f > 0.01, s.isActive { s.left = e / f - e }
            s.layer = n(info?["current_layer"]).map { Int($0) }; s.layers = n(info?["total_layer"]).map { Int($0) }
            s.nozzles = heads.compactMap { heat(all[$0]) }; s.bed = heat(all["heater_bed"])
        case .prusaLink:
            let o = try await json("/api/v1/status"), p = o["printer"] as? [String: Any], job = o["job"] as? [String: Any]
            s.state = switch p?["state"] as? String { case "PRINTING": .printing; case "PAUSED": .paused; case "FINISHED": .finished; case "ERROR": .failed; case "ATTENTION", "BUSY": .busy; default: .idle }
            if p?["state"] as? String == "ATTENTION" { s.note = "The printer needs you. Look at its screen." }
            s.progress = fraction(n(job?["progress"]).map { $0 / 100 }); s.elapsed = n(job?["time_printing"]); s.left = n(job?["time_remaining"])
            s.nozzles = [heat(p, "temp_nozzle", "target_nozzle")].compactMap { $0 }; s.bed = heat(p, "temp_bed", "target_bed")
            if job != nil, let f = (try? await json("/api/v1/job"))?["file"] as? [String: Any] { s.file = text(f["display_name"]) ?? text(f["name"]) }
        }
        return s
    }

    public enum Control: Sendable { case pause, resume, stop }
    public func control(_ c: Control) async throws {
        var r: URLRequest
        switch server.kind {
        case .octoPrint:
            r = try request("/api/job"); r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: c == .stop ? ["command": "cancel"] : ["command": "pause", "action": c == .pause ? "pause" : "resume"])
        case .moonraker:
            // answers only once the printer has done it, which can take a while
            r = try request("/printer/print/\(c == .stop ? "cancel" : c == .pause ? "pause" : "resume")", timeout: 60); r.httpMethod = "POST"
        case .prusaLink:
            guard let id = ((try await json("/api/v1/status")["job"] as? [String: Any])?["id"] as? NSNumber)?.intValue else { throw Refusal("\(server.title) isn't printing.") }
            r = try request("/api/v1/job/\(id)\(c == .stop ? "" : c == .pause ? "/pause" : "/resume")"); r.httpMethod = c == .stop ? "DELETE" : "PUT"
        }
        _ = try await answer(r, conflict: "\(server.title) can't do that right now.")
    }

    /// Where its camera's pictures are, or nil if it has none.
    public func camera() async -> URL? {
        switch server.kind {
        case .octoPrint:
            let w = (try? await json("/api/settings"))?["webcam"] as? [String: Any]
            if w?["webcamEnabled"] as? Bool == false { return nil }
            // The stream's address is for browsers. The snapshot's is often one that only OctoPrint itself can reach.
            let stream = (w?["streamUrl"] as? String).flatMap { $0.contains("action=stream") ? $0.replacingOccurrences(of: "action=stream", with: "action=snapshot") : nil }
            return [stream, w?["snapshotUrl"] as? String].lazy.compactMap { $0 }.compactMap(place).first
        case .moonraker:
            let all = (try? await json("/server/webcams/list"))?["result"] as? [String: Any]
            return (all?["webcams"] as? [[String: Any]] ?? []).lazy.filter { $0["enabled"] as? Bool != false }.compactMap { $0["snapshot_url"] as? String }.compactMap(place).first
        case .prusaLink: return try? server.url("/api/v1/cameras/snap")
        }
    }
    /// Only on the printer's own machine, whatever its settings say.
    func place(_ text: String) -> URL? {
        guard !text.isEmpty, let base = server.base, let host = base.host(), var c = URLComponents(string: text) else { return nil }
        if c.host == nil {
            guard text.hasPrefix("/"), !text.hasPrefix("//") else { return nil }
            c.scheme = base.scheme; c.host = host
            c.port = server.kind == .moonraker && base.port == 7125 ? nil : base.port          // Moonraker's own port has no camera: the web page's does
        } else if ["127.0.0.1", "localhost", "::1"].contains(c.host) { c.host = host }
        guard c.host?.lowercased() == host.lowercased(), ["http", "https"].contains(c.scheme?.lowercased()) else { return nil }
        return c.url
    }
    public func picture(from u: URL) async throws -> Data {
        // the key only goes along to PrusaLink, whose camera is part of it
        var r = server.kind == .prusaLink ? try request("/api/v1/cameras/snap") : URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        r.setValue("image/*", forHTTPHeaderField: "Accept")
        let d = try await answer(r, within: 8)
        guard d.count < 20_000_000 else { throw Refusal("The camera's picture is too big.") }
        return d
    }
}
