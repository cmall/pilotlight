import XCTest
@testable import Pilotlight

final class PilotlightMobileTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func server(_ id: String, online: Bool = true) -> ServerSnapshot {
        ServerSnapshot(id: id, name: id, isOnline: online, updated: now)
    }

    private func alert(_ title: String = "studio is down", kind: AlertRecord.Kind = .down, at offset: TimeInterval = 0) -> AlertRecord {
        AlertRecord(date: now.addingTimeInterval(offset), serverID: "studio", serverName: "studio", kind: kind, title: title, body: "")
    }

    private var preferences: NotificationPreferences {
        var p = NotificationPreferences()
        p.since = now.addingTimeInterval(-3_600)
        return p
    }

    func testOneMissingServerIsDownButAllMissingIsUnreachable() {
        let before = FleetSnapshot(date: now, servers: [server("a"), server("b")], isReachable: true)
        let known = [("a", "a"), ("b", "b")].map { (id: $0.0, name: $0.1) }

        let oneDown = FleetSnapshot.merge(previous: before, fetched: [server("a")], known: known, now: now)
        XCTAssertEqual(oneDown.down.map(\.id), ["b"])
        XCTAssertEqual(oneDown.servers.last?.offlineSince, now)

        let away = FleetSnapshot.merge(previous: before, fetched: [], known: known, now: now.addingTimeInterval(900))
        XCTAssertFalse(away.isReachable)
        XCTAssertTrue(away.down.isEmpty)
        XCTAssertEqual(away.date, now, "keeps showing when the data was good")
    }

    @MainActor func testOwnAlertsFireOnceAndRecover() {
        let known = [(id: "a", name: "a"), (id: "b", name: "b")]
        let up = FleetSnapshot(date: now, servers: [server("a"), server("b")], isReachable: true)
        var down = FleetSnapshot.merge(previous: up, fetched: [server("a")], known: known, now: now)
        XCTAssertEqual(StatusRefresher.ownAlerts(previous: up, fleet: &down).map(\.kind), [.down])
        var still = FleetSnapshot.merge(previous: down, fetched: [server("a")], known: known, now: now)
        XCTAssertTrue(StatusRefresher.ownAlerts(previous: down, fleet: &still).isEmpty)
        var back = FleetSnapshot.merge(previous: still, fetched: [server("a"), server("b")], known: known, now: now)
        XCTAssertEqual(StatusRefresher.ownAlerts(previous: still, fleet: &back).map(\.kind), [.recovered])
    }

    @MainActor func testClosedLaptopIsAwayNotDown() {
        var laptop = server("a")
        laptop.portable = true
        let up = FleetSnapshot(date: now, servers: [laptop, server("b")], isReachable: true)
        var fleet = FleetSnapshot.merge(previous: up, fetched: [server("b")], known: [(id: "a", name: "a"), (id: "b", name: "b")], now: now)
        XCTAssertTrue(fleet.down.isEmpty)
        XCTAssertEqual(fleet.servers.first?.isAway, true)
        XCTAssertTrue(StatusRefresher.ownAlerts(previous: up, fleet: &fleet).isEmpty)
        // A Mac on an older version still logs it as down.
        var fromOldMac = alert()
        fromOldMac.serverID = "a"
        XCTAssertTrue(StatusRefresher.isLaptopNoise(fromOldMac, ["a"]))
        XCTAssertFalse(StatusRefresher.isLaptopNoise(alert(), ["a"]))
    }

    func testSameIncidentFromTwoMacsNotifiesOnce() {
        var state = AlertInbox.State()
        let first = AlertInbox.merge([alert(), alert(at: 20)], delivered: false, into: &state, preferences: preferences, now: now)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(state.alerts.count, 1)
        XCTAssertTrue(AlertInbox.merge([alert(at: 40)], delivered: false, into: &state, preferences: preferences, now: now).isEmpty)
        // A second outage later is news again.
        XCTAssertEqual(AlertInbox.merge([alert(at: 1_000)], delivered: false, into: &state, preferences: preferences, now: now.addingTimeInterval(1_000)).count, 1)
    }

    func testNothingFromBeforePairingOrAlreadyPushedOrUnwanted() {
        var state = AlertInbox.State()
        XCTAssertTrue(AlertInbox.merge([alert(at: -7_200)], delivered: false, into: &state, preferences: preferences, now: now).isEmpty)
        XCTAssertTrue(AlertInbox.merge([alert()], delivered: true, into: &state, preferences: preferences, now: now).isEmpty)
        XCTAssertTrue(AlertInbox.merge([alert(at: 5)], delivered: false, into: &state, preferences: preferences, now: now).isEmpty)
        var quiet = preferences
        quiet.problemsOnly = true
        XCTAssertTrue(AlertInbox.merge([alert("studio is back online", kind: .recovered)], delivered: false, into: &state, preferences: quiet, now: now).isEmpty)
        XCTAssertEqual(state.alerts.count, 3, "all of them are still listed")
    }

    func testCloudRecordNameIsSharedBetweenMacs() {
        let bucketStart = Date(timeIntervalSince1970: 1_800_000_000) // a multiple of 300
        let a = alert(), b = AlertRecord(date: bucketStart.addingTimeInterval(100), serverID: "studio", serverName: "studio",
                                         kind: .down, title: "studio is down", body: "other words")
        XCTAssertEqual(CloudAlerts.recordName(for: a), CloudAlerts.recordName(for: b))
        XCTAssertNotEqual(CloudAlerts.recordName(for: a), CloudAlerts.recordName(for: alert(at: 400)))
        XCTAssertEqual(CloudAlerts.alert(from: CloudAlerts.record(for: a)), a)
    }

    func testPairingLinkRoundTrip() {
        let link = PairingLink(networkKey: "AAAAA-BBBBB", hosts: ["studio", "100.64.0.1", "[fd7a::1]:52741"])
        XCTAssertEqual(PairingLink(url: link.url), link)
        XCTAssertNil(PairingLink(url: URL(string: "pilotlight://pair?host=x")!))
        XCTAssertNil(PairingLink(url: URL(string: "https://pair?key=x")!))
    }

    @MainActor func testTrendKeepsGaps() {
        var history = SampleHistory()
        for i in 0..<60 where i < 20 || i > 40 {
            history.append(Sample(t: now.addingTimeInterval(Double(i - 59) * 60), cpuUser: 0.5, cpuSystem: 0, memApp: 1, memWired: 0,
                                  memCompressed: 0, swapUsed: 0, pressure: 1, netIn: 1, netOut: 1, load1: 0, diskFree: nil, thermal: 0))
        }
        let trend = Trend(history, now: now, points: 30)
        XCTAssertEqual(trend.cpu.count, 30)
        XCTAssertNil(trend.cpu[15])
        XCTAssertEqual(trend.cpu.last, 0.5)
        XCTAssertEqual(TrendLine.runs(trend.cpu).count, 2)
    }

    func testTailscaleRange() {
        XCTAssertTrue(LocalAddresses.isTailscale("100.101.102.103"))
        XCTAssertFalse(LocalAddresses.isTailscale("100.128.0.1"))
        XCTAssertFalse(LocalAddresses.isTailscale("192.168.1.2"))
    }
}
