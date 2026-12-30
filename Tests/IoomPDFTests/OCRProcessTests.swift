import Foundation
import XCTest
@testable import IoomPDF

final class OCRProcessTests: XCTestCase {
    func testLaunchFailureDoesNotStartPreparation() {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/nonexistent-ocr-\(UUID().uuidString)")
        XCTAssertThrowsError(try worker.runOCRWorker { XCTFail("Preparation ran without a worker") })
    }

    func testFailureAfterClosingOutputStillReportsItsStatus() throws {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/bin/sh")
        worker.arguments = ["-c", "exec 1>&-; exit 23"]
        let pipe = Pipe()
        worker.standardOutput = pipe
        let bytes = try worker.runOCRWorker { pipe.fileHandleForReading.readDataToEndOfFile() }
        XCTAssertTrue(bytes.isEmpty)
        XCTAssertFalse(worker.isRunning)
        XCTAssertEqual(worker.terminationStatus, 23)
    }

    func testDrainsOutputLargerThanPipeBeforeJoining() throws {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/usr/bin/head")
        worker.arguments = ["-c", "1048576", "/dev/zero"]
        let pipe = Pipe()
        worker.standardOutput = pipe
        let bytes = try worker.runOCRWorker { pipe.fileHandleForReading.readDataToEndOfFile() }
        XCTAssertEqual(bytes.count, 1 << 20)
        XCTAssertEqual(worker.terminationStatus, 0)
    }
}
