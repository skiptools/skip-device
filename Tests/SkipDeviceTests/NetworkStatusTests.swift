// Copyright 2026-2026 Skip
// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import SkipDevice
#if !SKIP && !SKIP_BRIDGE
import Network
#endif

final class NetworkStatusTests: XCTestCase {
    func testOneTimeChecksCanBeRepeated() async {
        // Exercise both async calls without assuming the host has a particular network.
        for _ in 0..<2 {
            _ = await NetworkStatus.vpnStatus()
            _ = await NetworkStatus.isWiFiConnected()
        }
    }

    #if !SKIP && !SKIP_BRIDGE
    func testPreferredInterfaceEvidence() {
        XCTAssertEqual(NetworkStatus.vpnStatus(for: nil), .unknown)
        XCTAssertEqual(NetworkStatus.vpnStatus(for: .other), .detected)
        XCTAssertEqual(NetworkStatus.vpnStatus(for: .wifi), .notDetected)
        XCTAssertEqual(NetworkStatus.vpnStatus(for: .cellular), .notDetected)
        XCTAssertEqual(NetworkStatus.vpnStatus(for: .wiredEthernet), .notDetected)
    }
    #endif
}
