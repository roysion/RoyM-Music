import XCTest
import Foundation
import CoreGraphics

/// Offline UI smoke tests for RoyM音乐.
///
/// The app falls back to its bundled demo catalogue when no online sources are
/// configured, so every flow here runs without network access. Each test
/// launches a fresh process with `-uiTestsSkipOnboarding`; RootView uses that
/// test-only launch argument to bypass the first-run cover while leaving the
/// persisted onboarding setting untouched.
///
/// Launch arguments used by every test:
/// - `-uiTestsDisableAnimations`: skips repeating/transition animations.
/// - `-uiTestsDisableIndeterminateProgress`: swaps indeterminate ProgressViews
///   for static glyphs so XCUITest can reach an idle state.
/// - `-uiTestsFreezePlaybackClockUI`: replaces the player/mini-player progress
///   displays (and the karaoke cover preview) with static UI. Playback logic
///   still runs; only the views driven by `PlaybackClock` are removed.
/// - `-AppleLanguages (zh-Hans)` / `-AppleLocale zh_CN`: pins the app to
///   Simplified Chinese because the assertions below use Chinese labels.
final class RoyMMusicUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        // Mounting several full-screen tabs can spend well over a minute in
        // XCUITest's "wait for app to idle" overhead on CI (run 51293139579
        // passed the home/tab smoke at 119.4s). Use the per-test allowance,
        // still below the workflow's 300s maximum, instead of flaking against
        // the global 2-minute default.
        executionTimeAllowance = 240
        app = XCUIApplication()
        app.launchArguments = [
            "-uiTestsSkipOnboarding",
            "-uiTestsDisableAnimations",
            "-uiTestsDisableIndeterminateProgress",
            "-uiTestsFreezePlaybackClockUI",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN"
        ]
        app.launch()
    }

    override func tearDownWithError() throws {
        // A failed interaction can leave the previous test's player or sheet
        // on screen; terminating explicitly keeps the next launch deterministic.
        app.terminate()
        // Wait for teardown instead of racing the next test's launch. This is
        // especially important after the player test fails with the
        // full-screen player still presented.
        _ = app.wait(for: .notRunning, timeout: 10)
        app = nil
    }

    // MARK: - Smoke tests

    func testHomeDiscoveryAndTabNavigation() {
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 30),
            "应用应在前台启动"
        )
        XCTAssertTrue(
            app.staticTexts["发现"].waitForExistence(timeout: 30),
            "首页应显示「发现」标题"
        )
        for title in ["首页", "搜索", "音乐库", "音源"] {
            let tab = tabButton(title)
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "底部标签「\(title)」应存在")
            XCTAssertTrue(tab.isHittable, "底部标签「\(title)」应可点击")
        }
        XCTAssertTrue(tabButton("首页").isSelected, "启动后应停留在首页")

        selectTab("音乐库")
        XCTAssertTrue(app.staticTexts["音乐库"].waitForExistence(timeout: 10), "应切换到音乐库")
        selectTab("音源")
        XCTAssertTrue(app.staticTexts["音源"].waitForExistence(timeout: 10), "应切换到音源页")
        selectTab("首页")
        XCTAssertTrue(app.staticTexts["发现"].waitForExistence(timeout: 10), "应返回首页")
        // The Search tab's selection, auto-focused keyboard, and field are
        // covered by testSearchKeyboardDismissalAndTabNavigation. Selecting it
        // here too makes this already-slow four-tab smoke test hostage to the
        // keyboard's XCUITest idle wait; the tab button itself was verified
        // above and the dedicated search test switches to it.
    }

    func testDemoHeroPlayerPlayPauseAndEdgeSwipeBack() {
        let hero = waitForHittableHero()
        hero.tap()

        let closePlayer = app.buttons["收起播放器"]
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 15), "点击今日精选后应打开播放页")

        let playPausePredicate = NSPredicate(format: "label == %@ OR label == %@", "暂停", "播放")
        guard let loadedPlayPause = waitForHittableButton(matching: playPausePredicate, timeout: 15) else {
            XCTFail("播放页应提供播放/暂停按钮")
            return
        }
        XCTAssertTrue(waitUntil(timeout: 10) { loadedPlayPause.isEnabled }, "播放控制应完成加载")

        // The hero starts playback, but the test accepts either initial state
        // and proves both directions of the play/pause toggle.
        for _ in 0..<2 {
            guard let playPause = waitForHittableButton(matching: playPausePredicate, timeout: 5) else {
                XCTFail("播放页的播放/暂停按钮应保持可点击")
                return
            }
            let expected = playPause.label == "暂停" ? "播放" : "暂停"
            playPause.tap()
            guard let toggled = waitForHittableButton(
                matching: NSPredicate(format: "label == %@", expected),
                timeout: 10
            ) else {
                XCTFail("点击播放/暂停后按钮应变为「\(expected)」")
                return
            }
            XCTAssertTrue(waitUntil(timeout: 5) { toggled.isEnabled }, "播放控制应保持可操作")
        }

        // Leave playback paused so the player clock / Home playing indicator do
        // not keep the app busy while the remaining assertions run.
        if let pause = waitForHittableButton(
            matching: NSPredicate(format: "label == %@", "暂停"),
            timeout: 3
        ) {
            pause.tap()
            XCTAssertNotNil(
                waitForHittableButton(
                    matching: NSPredicate(format: "label == %@", "播放"),
                    timeout: 10
                ),
                "暂停后播放按钮应可操作"
            )
        }

        // The player's edge gesture is a plain drag that must begin in the
        // left-edge strip (not UIScreenEdgePanGestureRecognizer: XCUITest's
        // synthesized touches are never classified as screen-edge touches).
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.55))
        let target = app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.55))
        // A short hold before and after the drag makes the synthesized event a
        // continuous pan rather than a tap/flick on a loaded CI simulator.
        edge.press(
            forDuration: 0.2,
            thenDragTo: target,
            withVelocity: .slow,
            thenHoldForDuration: 0.2
        )
        let dismissedByEdgeSwipe = waitForDisappearance(of: closePlayer, timeout: 10)
        if !dismissedByEdgeSwipe {
            // Leave the app on the home screen before reporting the failure.
            // A test that ends with the full-screen player still presented can
            // make the following test's launch wait for an unusually long time.
            if closePlayer.exists, closePlayer.isHittable {
                closePlayer.tap()
            }
            _ = waitForDisappearance(of: closePlayer, timeout: 5)
        }
        XCTAssertTrue(dismissedByEdgeSwipe, "从左边缘右滑应收起播放页")
        XCTAssertTrue(app.staticTexts["发现"].waitForExistence(timeout: 10), "收起播放页后应回到首页")
    }

    func testSearchKeyboardDismissalAndTabNavigation() {
        XCTAssertTrue(app.staticTexts["发现"].waitForExistence(timeout: 30), "首页应显示「发现」标题")
        selectTab("搜索")

        let field = app.textFields["搜索歌曲、歌手、专辑"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "搜索页应显示搜索框")
        field.tap()
        field.typeText("NOVA")
        XCTAssertEqual(
            (field.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            "NOVA",
            "搜索框应接受输入"
        )

        // The summary only exists once the debounced search produced a result
        // set, so its identifier is a stable signal even if a future result
        // count or localization changes.
        let resultSummary = app.staticTexts["search-result-summary"]
        XCTAssertTrue(resultSummary.waitForExistence(timeout: 15), "应出现内置示例音源的搜索结果")
        XCTAssertTrue(
            resultSummary.label.hasPrefix("找到 "),
            "搜索结果应来自内置示例音源，实际摘要为「\(resultSummary.label)」"
        )

        let keyboard = app.keyboards.firstMatch
        if keyboard.waitForExistence(timeout: 3) {
            let done = app.buttons["完成"]
            if done.waitForExistence(timeout: 1), done.isHittable {
                done.tap()
            } else {
                // SearchView's ScrollView has a simultaneous tap gesture that
                // also dismisses the keyboard.
                resultSummary.tap()
            }
            XCTAssertTrue(waitForDisappearance(of: keyboard, timeout: 5), "键盘应收起")
        }

        selectTab("音源")
        XCTAssertTrue(app.staticTexts["音源"].waitForExistence(timeout: 10), "应切换到音源页")
    }

    // MARK: - Helpers

    /// The home carousel auto-advances, so look through all visible hero cards
    /// and only tap one that is currently hittable.
    private func waitForHittableHero() -> XCUIElement {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", "今日精选：")
        guard let hero = waitForHittableButton(matching: predicate, timeout: 30) else {
            XCTFail("首页应显示可点击的今日精选卡片")
            return app.buttons.matching(predicate).firstMatch
        }
        return hero
    }

    /// Returns the first matching button that the user can actually tap.
    /// This keeps the tests working when SwiftUI keeps an off-screen carousel
    /// page or a covered view in the accessibility hierarchy.
    private func waitForHittableButton(
        matching predicate: NSPredicate,
        timeout: TimeInterval
    ) -> XCUIElement? {
        var found: XCUIElement?
        let succeeded = waitUntil(timeout: timeout) {
            let query = self.app.buttons.matching(predicate)
            for index in 0..<query.count {
                let candidate = query.element(boundBy: index)
                if candidate.exists, candidate.isHittable {
                    found = candidate
                    return true
                }
            }
            return false
        }
        return succeeded ? found : nil
    }

    /// The tab bar carries stable identifiers because labels such as "音源"
    /// also exist on search source-filter buttons.
    private func tabButton(_ title: String) -> XCUIElement {
        let raw: String
        switch title {
        case "首页": raw = "home"
        case "搜索": raw = "search"
        case "音乐库": raw = "library"
        case "音源": raw = "sources"
        default: raw = title
        }
        return app.buttons["bottom-tab-\(raw)"]
    }

    private func selectTab(
        _ title: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let tab = tabButton(title)
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "底部标签「\(title)」应存在", file: file, line: line)
        XCTAssertTrue(tab.isHittable, "底部标签「\(title)」应可点击", file: file, line: line)
        tab.tap()
        XCTAssertTrue(
            waitUntil(timeout: 5) { tab.isSelected },
            "底部标签「\(title)」应处于选中状态",
            file: file,
            line: line
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return true
    }

    private func waitForDisappearance(of element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while element.exists {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return true
    }
}
