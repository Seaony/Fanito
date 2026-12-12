import IOKit
import XCTest
@testable import Fanito

final class SensorRecoveryTests: XCTestCase {
    private final class FakeSMC {
        var now = 0.0
        var openCount = 0
        var closed: [io_connect_t] = []
        var failOpen = false
        var readError = kIOReturnSuccess
        var missing = false
        var keyInfoReads = 0
        var type = "ui8 "
        var bytes: [UInt8]?

        func reader() -> SMCSensorReader {
            SMCSensorReader(probes: .init(
                uptime: { self.now },
                open: {
                    self.openCount += 1
                    return self.failOpen ? 0 : io_connect_t(self.openCount)
                },
                close: { self.closed.append($0) },
                call: { port, input, output in
                    guard self.readError == kIOReturnSuccess else { return self.readError }
                    if input.data8 == 9 {
                        self.keyInfoReads += 1
                        output.result = self.missing ? 0x84 : 0
                        output.keyInfo.dataType = SMCSensorReader.fourCharacterCode(self.type)!
                        output.keyInfo.dataSize = UInt32(self.bytes?.count ?? 1)
                    } else {
                        withUnsafeMutableBytes(of: &output.bytes) { raw in
                            raw.copyBytes(from: self.bytes ?? [UInt8(port)])
                        }
                    }
                    return kIOReturnSuccess
                }
            ))
        }
    }

    func testDecodesSignedTemperaturesAndRPMWithoutMixingByteOrders() {
        func read(_ type: String, _ bytes: [UInt8]) -> Double? {
            let smc = FakeSMC()
            smc.type = type
            smc.bytes = bytes
            return smc.reader().value(for: "Test")
        }
        XCTAssertEqual(read("ui16", [0x12, 0x34]), 4660)
        XCTAssertEqual(read("ui32", [1, 2, 3, 4]), 16_909_060)
        XCTAssertEqual(read("fpe2", [0x21, 0x98]), 2150)
        XCTAssertEqual(read("flt ", [0x00, 0x60, 0x06, 0x45]), 2150)
        XCTAssertEqual(read("sp78", [0xfe, 0x80]), -1.5)
        for (format, fractionalBits) in [("sp1e", 14), ("sp3c", 12), ("sp4b", 11), ("sp5a", 10),
                                          ("sp69", 9), ("sp87", 7), ("sp96", 6), ("spa5", 5),
                                          ("spb4", 4), ("spf0", 0)] {
            let bits = UInt16(bitPattern: Int16(-1) << fractionalBits)
            XCTAssertEqual(read(format, [UInt8(bits >> 8), UInt8(bits & 255)]), -1, format)
        }
        XCTAssertNil(read("ui16", [1]))
        XCTAssertNil(read("flt ", [1, 2]))
        XCTAssertNil(read("ui8 ", []))
        XCTAssertNil(read("ui8 ", Array(repeating: 0, count: 33)))
        XCTAssertNil(read("????", [0, 0]))
    }

    func testOnlyNonessentialMissingKeysAreNegativelyCached() {
        let smc = FakeSMC()
        let reader = smc.reader()
        smc.missing = true
        for key in ["FNum", "F0Ac", "F0Md"] { XCTAssertNil(reader.value(for: key)) }
        smc.missing = false
        XCTAssertEqual(reader.value(for: "FNum"), 1)
        XCTAssertEqual(reader.value(for: "F0Ac"), 1)
        XCTAssertNil(reader.value(for: "F0Md"))
        XCTAssertEqual(smc.keyInfoReads, 5)
    }

    func testOpenFailureBacksOffAcrossKeysAndRecovers() {
        let smc = FakeSMC()
        smc.failOpen = true
        let reader = smc.reader()
        XCTAssertNil(reader.value(for: "FNum"))
        XCTAssertNil(reader.value(for: "F0Ac"))
        XCTAssertEqual(smc.openCount, 1)
        smc.now += 2
        smc.failOpen = false
        XCTAssertEqual(reader.value(for: "FNum"), 2)
        XCTAssertTrue(smc.closed.isEmpty)
    }

    func testLostConnectionDropsCachesAndReopens() {
        let smc = FakeSMC()
        let reader = smc.reader()
        XCTAssertEqual(reader.value(for: "FNum"), 1)
        smc.missing = true
        XCTAssertNil(reader.value(for: "Ftst"))
        XCTAssertNil(reader.value(for: "Ftst"))
        XCTAssertEqual(smc.keyInfoReads, 2)

        smc.readError = MACH_SEND_INVALID_DEST
        XCTAssertNil(reader.value(for: "FNum"))
        XCTAssertNil(reader.value(for: "F0Ac"))
        XCTAssertEqual(smc.closed, [1])
        XCTAssertEqual(smc.openCount, 1)

        smc.now += 2
        smc.readError = kIOReturnSuccess
        smc.missing = false
        XCTAssertEqual(reader.value(for: "Ftst"), 2)
        XCTAssertEqual(reader.value(for: "FNum"), 2)
        XCTAssertEqual(smc.keyInfoReads, 4)
    }

    func testReadErrorKeepsWorkingConnection() {
        let smc = FakeSMC()
        let reader = smc.reader()
        smc.readError = kIOReturnBusy
        XCTAssertNil(reader.value(for: "FNum"))
        smc.readError = kIOReturnSuccess
        XCTAssertEqual(reader.value(for: "FNum"), 1)
        XCTAssertTrue(smc.closed.isEmpty)
    }
}
