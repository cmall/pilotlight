import XCTest
@testable import Pilotlight

final class BackgroundServiceTests: XCTestCase {
    func testReadsWhatTheInstallerWrites() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"networkKey":"a \"key\"","agentID":"A","port":6000,"keepTailscaleRunning":true,"data":"/tmp/x"}"#.utf8).write(to: url)
        let config = try BackgroundService.readConfig(url)
        XCTAssertEqual(config.networkKey, "a \"key\"")
        XCTAssertEqual(config.port, 6000)
        XCTAssertEqual(config.keepTailscaleRunning, true)
        XCTAssertNil(config.name)
    }

    func testReadsPS() {
        let read = ProcessSampler.parsePS("    1  61:02.34  5120\n  415   0:00.50    64\nnonsense\n")
        XCTAssertEqual(read[1]?.memory, 5120 * 1024)
        XCTAssertEqual(Double(read[1]?.cpuNanos ?? 0) / 1e9, 3662.34, accuracy: 0.001)
        XCTAssertEqual(read[415], .init(cpuNanos: 500_000_000, memory: 65536))
        XCTAssertEqual(read.count, 2)
    }

    func testSeesOtherUsersProcesses() {
        let own = ProcessSampler().sample(systemCPU: 0, cpuCount: 1)
        let all = ProcessSampler(seesAllUsers: true).sample(systemCPU: 0, cpuCount: 1)
        XCTAssertGreaterThan(own.hiddenCount, 20)
        XCTAssertLessThan(all.hiddenCount, 10)
    }
}
