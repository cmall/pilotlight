import Foundation

nonisolated extension FleetSnapshot {
    /// Made-up data for the widget picker, before the app is connected.
    static let sample: FleetSnapshot = {
        let now = Date()
        func server(_ name: String, cpu: Double, memory: Double, seed: Double) -> ServerSnapshot {
            let total: UInt64 = 16 << 30
            var history = SampleHistory()
            func sample(at t: Date, _ c: Double) -> Sample {
                Sample(t: t, cpuUser: c * 0.7, cpuSystem: c * 0.3, memApp: UInt64(Double(total) * memory * 0.6),
                       memWired: UInt64(Double(total) * memory * 0.25), memCompressed: UInt64(Double(total) * memory * 0.15),
                       swapUsed: 0, pressure: 1, netIn: 4e6 * c, netOut: 9e6 * c, load1: 2, diskFree: 412 << 30, thermal: 0)
            }
            for i in 0..<120 {
                let x = Double(i)
                history.append(sample(at: now.addingTimeInterval((x - 119) * 30),
                                      max(0.02, cpu + 0.12 * sin(x / 7 + seed) + 0.06 * sin(x / 2.3 + seed))))
            }
            return ServerSnapshot(id: name, name: name, isOnline: true, updated: now, bootTime: now.addingTimeInterval(-19 * 86_400),
                                  memoryTotal: total, sample: sample(at: now, cpu), trend: Trend(history, now: now))
        }
        var studio = server("Studio", cpu: 0.34, memory: 0.62, seed: 1)
        studio.media = MediaSnapshot(
            t: now,
            services: [ServiceStatus(kind: .plex, url: "", version: nil, state: .ok)],
            sessions: [PlaybackSession(id: "1", user: "Alex", title: "Night Train", subtitle: "S1 · E4", mediaType: "episode",
                                       player: "Living Room", state: "playing", progress: 0.42, duration: 2_700,
                                       decision: "Direct Play", bandwidth: 1.4e6, isLocal: true)],
            history: [],
            downloads: [DownloadItem(id: "2", title: "Harbour Lights", client: .transmission, state: .downloading,
                                     progress: 0.68, size: 4 << 30, remaining: 1 << 30, rate: 12e6)],
            clients: [])
        studio.internet = InternetHealth(
            t: now, isUp: true, hasLocalNetwork: true, latencyMs: 12, since: now.addingTimeInterval(-86_400), outages: [],
            latency: (0..<60).map { LatencyPoint(t: now.addingTimeInterval(Double($0 - 59) * 60), ms: 12 + 3 * sin(Double($0) / 4)) },
            speedTests: [SpeedTestResult(t: now, download: 940e6, upload: 105e6)], isSpeedTester: true, speedTestRunning: false)
        return FleetSnapshot(date: now, servers: [server("Closet", cpu: 0.12, memory: 0.41, seed: 3), studio], isReachable: true)
    }()
}
