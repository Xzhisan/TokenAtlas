import UIKit
import XCTest

final class FirstConnectionUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let connect = app.buttons["sync.status"]
        XCTAssertTrue(connect.waitForExistence(timeout: 12))
        try XCTSkipUnless(connect.label.contains("连接 iCloud 同步文件夹"),
                          "Folder onboarding applies to a build without automatic CloudDocuments and without a saved folder.")
    }

    func testWaitingRowOpensFilesAndCanRetryFromManualRefresh() {
        openFolderPicker(from: "sync.status")
        dismissFolderPicker()
        openFolderPicker(from: "sync.refresh")
        dismissFolderPicker()
    }

    func testManualRefreshCanOpenFilesImmediatelyAfterLaunch() {
        openFolderPicker(from: "sync.refresh")
        dismissFolderPicker()
        openFolderPicker(from: "sync.status")
        dismissFolderPicker()
    }

    func testColdWidgetLinkCanSwitchFromQuotaDetailsToFiles() throws {
        let hasSnapshot = app.descendants(matching: .any)["snapshot.timestamp"].waitForExistence(timeout: 2)
        app.terminate()
        app.open(try XCTUnwrap(URL(string: "tokenatlas-phone://quotas")))
        if hasSnapshot {
            XCTAssertTrue(app.navigationBars["剩余额度"].waitForExistence(timeout: 10))
            app.buttons["完成"].tap()
            openFolderPicker(from: "sync.status")
        } else {
            openFolderPicker(from: "sync.connectFromDetails")
        }
        dismissFolderPicker()
    }

    private var pickerCancel: XCUIElement {
        let names = ["Cancel", "取消", "Close", "关闭", "取消选择"]
        return app.buttons.matching(NSPredicate(format: "label IN %@ OR identifier IN %@", names, names)).firstMatch
    }

    private func openFolderPicker(from id: String, file: StaticString = #filePath, line: UInt = #line) {
        let entry = app.buttons[id]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(entry.isHittable, file: file, line: line)
        entry.tap()
        XCTAssertTrue(pickerCancel.waitForExistence(timeout: 10), "The system picker did not open.", file: file, line: line)
        let confirmNames = ["Open", "Done", "Choose", "Select", "打开", "选取", "选择", "完成"]
        let browseNames = ["Browse", "浏览", "Recents", "最近项目", "iCloud Drive", "iCloud 云盘", "On My iPhone", "我的 iPhone"]
        let confirm = app.buttons.matching(NSPredicate(format: "label IN %@", confirmNames)).firstMatch
        let browse = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", browseNames)).firstMatch
        XCTAssertTrue(confirm.exists || browse.waitForExistence(timeout: 4),
                      "Expected the Files folder browser and its controls.", file: file, line: line)
    }

    private func dismissFolderPicker(file: StaticString = #filePath, line: UInt = #line) {
        pickerCancel.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == NO"), object: pickerCancel)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 6), .completed, file: file, line: line)
        XCTAssertTrue(app.buttons["sync.refresh"].isHittable, file: file, line: line)
    }
}

final class DashboardLaunchTests: XCTestCase {
    private let app = XCUIApplication()

    func testColdLaunchPaintsAnInteractiveDashboard() throws {
        app.terminate()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        let refresh = app.buttons["sync.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 7) && refresh.isHittable)
        let screenshot = app.screenshot()
        let pixels = try XCTUnwrap(screenshot.image.cgImage)
        // Sample the middle of the app so status bar indicators and the home indicator cannot satisfy this test.
        let width = 120, height = 180
        let cropped = try XCTUnwrap(pixels.cropping(to: CGRect(x: CGFloat(pixels.width) * 0.05, y: CGFloat(pixels.height) * 0.12,
                                                                width: CGFloat(pixels.width) * 0.9, height: CGFloat(pixels.height) * 0.73)))
        var rgb = [UInt8](repeating: 0, count: width * height * 4)
        let count = try rgb.withUnsafeMutableBytes { raw -> Int in
            let ctx = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            ctx.interpolationQuality = .high
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = raw.bindMemory(to: UInt8.self)
            return stride(from: 0, to: bytes.count, by: 4).filter { max(bytes[$0], bytes[$0 + 1], bytes[$0 + 2]) > 85 }.count
        }
        XCTAssertGreaterThan(count, width * height / 200, "The window is interactive but its dashboard is visually blank.")
    }

    func testColdAndWarmLinksReachTheDashboardDetails() throws {
        app.terminate()
        app.open(try XCTUnwrap(URL(string: "tokenatlas-phone://quotas")))
        XCTAssertTrue(app.navigationBars["剩余额度"].waitForExistence(timeout: 8))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["sync.refresh"].waitForExistence(timeout: 5))
        app.open(try XCTUnwrap(URL(string: "tokenatlas-phone://models")))
        XCTAssertTrue(app.navigationBars["来源与模型占比"].waitForExistence(timeout: 8))
    }
}
