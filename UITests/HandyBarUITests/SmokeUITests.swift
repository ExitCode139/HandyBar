import XCTest

/// Phase 0 UI smoke + Task 9 launch-hook case: launch the shell, open the
/// MenuBarExtra panel, and assert all 10 available modules' bilingual labels
/// render in the 4-column SF Symbols icon grid (grid redesign 2026-12-21;
/// planned-cell — greyed + phase-tag — assertions are a TODO for ⑭⑮). Also
/// verifies the footer 「设置…」 row opens Settings, and that
/// `HANDBAR_OPEN_UPSCALER=1` opens the standalone upscaler window at launch.
///
/// NOTE (task-6 carry-over #1/#2/#3): this suite could NOT be executed in the
/// build environment — macOS refused to launch the XCUITest runner
/// ("Timed out while enabling automation mode" / "test runner hung before
/// establishing connection"), reproduced with a minimal baseline UI-test
/// project, i.e. an environment/TCC restriction, not an app defect. Locale
/// forcing and the status-item lookup below are therefore best-effort and
/// unverified; assertions accept both `en` and `zh-Hans` forms so the suite is
/// robust to the host locale either way.
final class SmokeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Panel contents

    /// Module area renders as a 4-column SF Symbols icon grid (panel width
    /// 360, grid redesign 2026-12-21): every available module is one cell
    /// whose label is `Text(LocalizedStringKey(module.titleKey))` →
    /// `staticTexts`-locatable. All 10 modules became available at ⑬ 收官,
    /// so no planned rows remain — the old "at least one Phase 2 tag"
    /// assertion was obsolete and is replaced by full-grid label coverage.
    ///
    /// TODO (⑭⑮): when the next-phase modules ship, add the planned-cell
    /// assertions here (dimmed cell + `Phase N` corner tag).
    func test_panel_grid_lists_all_available_modules() throws {
        let app = launchApp()
        openPanel(from: app)

        let panel = app.windows.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "panel window did not open")

        // Pinned v1 anchor cell, pinned at the top of the panel.
        let upscaler = panel.staticTexts["Image Upscaler"]
        let upscalerZh = panel.staticTexts["图片放大器"]
        XCTAssertTrue(
            waitAnyExistence(of: [upscaler, upscalerZh], timeout: 10),
            "Image Upscaler row missing from panel"
        )

        // The other 9 available modules' bilingual labels (en / zh-Hans pairs
        // verbatim from Localizable.xcstrings `module.*.title`).
        let moduleLabels: [(en: String, zh: String)] = [
            ("Awake", "保持唤醒"),
            ("Color Picker", "取色器"),
            ("Power Rename", "批量重命名"),
            ("Image Resizer", "图片缩小"),
            ("Power OCR", "文字识别"),
            ("Light Switch", "深浅色切换"),
            ("Hosts Editor", "Hosts 编辑"),
            ("Mouse Utils", "鼠标工具"),
            ("ZoomIt", "ZoomIt"),
        ]
        for (en, zh) in moduleLabels {
            XCTAssertTrue(
                waitAnyExistence(of: [panel.staticTexts[en], panel.staticTexts[zh]], timeout: 5),
                "module label missing from panel grid: \(en) / \(zh)"
            )
        }
    }

    // MARK: - Settings reopen (carry-over #3)

    func test_panel_settings_row_opens_settings_window() throws {
        let app = launchApp()
        openPanel(from: app)

        let panel = app.windows.firstMatch
        let settingsRow = panel.buttons["Settings…"]
        let settingsRowZh = panel.buttons["设置…"]
        XCTAssertTrue(
            waitAnyExistence(of: [settingsRow, settingsRowZh], timeout: 10),
            "footer Settings… row not found in panel"
        )
        // Tapping the row triggers openSettings().
        if settingsRow.exists {
            settingsRow.click()
        } else {
            settingsRowZh.click()
        }

        // The Settings window shows content that is absent from the panel.
        let launchAtLogin = app.staticTexts["Launch at Login"]
        let launchAtLoginZh = app.staticTexts["登录时启动"]
        let general = app.staticTexts["General"]
        let generalZh = app.staticTexts["通用"]
        XCTAssertTrue(
            waitAnyExistence(of: [launchAtLogin, launchAtLoginZh, general, generalZh], timeout: 10),
            "Settings window did not open from the footer row"
        )
    }

    // MARK: - Upscaler window launch hook (Task 9)

    /// `HANDBAR_OPEN_UPSCALER=1` must open the standalone upscaler window at
    /// launch (and front it — LSUIElement apps don't come to the front on
    /// their own). Bypasses the "XCUITest can't click the menu bar status
    /// item" limitation for the panel-driven flow.
    func test_launch_hook_opens_upscaler_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_UPSCALER"] = "1"
        app.launch()

        // Empty-state drop zone is the upscaler window's signature element.
        let dropZone = app.staticTexts["Drag images here, or click to choose"]
        let dropZoneZh = app.staticTexts["拖拽图片到此处，或点击选择"]
        XCTAssertTrue(
            waitAnyExistence(of: [dropZone, dropZoneZh], timeout: 15),
            "upscaler window did not open via HANDBAR_OPEN_UPSCALER=1"
        )

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Image Upscaler' OR title == '图片放大'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "upscaler window title missing")
    }

    // MARK: - Awake window launch hook (地基④ Task 6)

    /// `HANDBAR_OPEN_AWAKE=1` opens the standalone awake window at launch
    /// （与 HANDBAR_OPEN_UPSCALER 对称；XCUITest 无法点菜单栏图标的既知限制，
    /// 钩子绕过该限制；执行环境同既有 UI 套件——owner GUI 会话人工验收）。
    func test_launch_hook_opens_awake_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_AWAKE"] = "1"
        app.launch()

        // The main toggle is the awake window's signature element.
        let toggle = app.staticTexts["Keep system awake"]
        let toggleZh = app.staticTexts["保持系统唤醒"]
        XCTAssertTrue(waitAnyExistence(of: [toggle, toggleZh], timeout: 15),
                      "awake window did not open via HANDBAR_OPEN_AWAKE=1")

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Keep Awake' OR title == '保持唤醒'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "awake window title missing")
    }

    // MARK: - Color-picker palette window launch hook（地基⑤ Task 6）

    /// `HANDBAR_OPEN_COLORPICKER=1` opens the standalone color-picker palette
    /// window at launch（与 HANDBAR_OPEN_AWAKE 对称；XCUITest 无法点菜单栏
    /// 图标的既知限制，钩子绕过该限制；执行环境同既有 UI 套件——owner GUI
    /// 会话人工验收）。
    func test_launch_hook_opens_colorpicker_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_COLORPICKER"] = "1"
        app.launch()

        // Signature element: the palette shows the empty-state hint on a fresh
        // history, but host UserDefaults may persist between runs — accept the
        // empty-state text OR the Clear button (present whenever history is
        // non-empty); either proves the window opened with palette content.
        let empty = app.staticTexts["No colors yet. Press ⌥⇧C anywhere to pick one."]
        let emptyZh = app.staticTexts["还没有取色。随时按 ⌥⇧C 取一个。"]
        let clear = app.buttons["Clear"]
        let clearZh = app.buttons["清空"]
        XCTAssertTrue(waitAnyExistence(of: [empty, emptyZh, clear, clearZh], timeout: 15),
                      "color-picker window did not open via HANDBAR_OPEN_COLORPICKER=1")

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Color Picker' OR title == '取色器'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "color-picker window title missing")
    }

    // MARK: - PowerOCR text-history window launch hook（地基⑥ Task 6）

    /// `HANDBAR_OPEN_POWEROCR=1` opens the standalone PowerOCR text-history
    /// window at launch（与 HANDBAR_OPEN_COLORPICKER 对称；XCUITest 无法点
    /// 菜单栏图标的既知限制，钩子绕过该限制；执行环境同既有 UI 套件——
    /// owner GUI 会话人工验收，只写不跑）。
    func test_launch_hook_opens_powerocr_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_POWEROCR"] = "1"
        app.launch()

        // Signature element: the window shows the empty-state hint on a fresh
        // history, but host UserDefaults may persist between runs — accept the
        // empty-state text OR the Clear button (present whenever history is
        // non-empty); either proves the window opened with history content.
        let empty = app.staticTexts["No text yet. Press ⌥⇧O anywhere to capture some."]
        let emptyZh = app.staticTexts["还没有识别文本。随时按 ⌥⇧O 框选识别。"]
        let clear = app.buttons["Clear"]
        let clearZh = app.buttons["清空"]
        XCTAssertTrue(waitAnyExistence(of: [empty, emptyZh, clear, clearZh], timeout: 15),
                      "power-ocr window did not open via HANDBAR_OPEN_POWEROCR=1")

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Power OCR' OR title == '文字识别'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "power-ocr window title missing")
    }

    // MARK: - PowerRename window launch hook（地基⑦ Task 5）

    /// `HANDBAR_OPEN_POWERRENAME=1` opens the standalone PowerRename window at
    /// launch（与 HANDBAR_OPEN_POWEROCR 对称；XCUITest 无法点菜单栏图标的既知
    /// 限制，钩子绕过该限制；执行环境同既有 UI 套件——owner GUI 会话人工验收，
    /// 只写不跑）。
    func test_launch_hook_opens_powerrename_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_POWERRENAME"] = "1"
        app.launch()

        // Signature element: the preview area's empty-state hint. The file
        // list is in-memory only (no persistence), so a fresh launch always
        // shows the empty state — no non-empty fallback needed.
        let empty = app.staticTexts["No files yet."]
        let emptyZh = app.staticTexts["暂无文件"]
        XCTAssertTrue(waitAnyExistence(of: [empty, emptyZh], timeout: 15),
                      "power-rename window did not open via HANDBAR_OPEN_POWERRENAME=1")

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'PowerRename' OR title == '批量重命名'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "power-rename window title missing")
    }

    // MARK: - ImageResizer window launch hook（地基⑧ Task 5）

    /// `HANDBAR_OPEN_IMAGERESIZER=1` opens the standalone ImageResizer window
    /// at launch（与 HANDBAR_OPEN_POWERRENAME 对称；XCUITest 无法点菜单栏图标的
    /// 既知限制，钩子绕过该限制；执行环境同既有 UI 套件——owner GUI 会话人工
    /// 验收，只写不跑）。
    func test_launch_hook_opens_imageresizer_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_IMAGERESIZER"] = "1"
        app.launch()

        // Signature element: the preview area's empty-state hint. The file
        // list is in-memory only (no persistence), so a fresh launch always
        // shows the empty state — no non-empty fallback needed.
        let empty = app.staticTexts["No files yet."]
        let emptyZh = app.staticTexts["暂无文件"]
        XCTAssertTrue(waitAnyExistence(of: [empty, emptyZh], timeout: 15),
                      "image-resizer window did not open via HANDBAR_OPEN_IMAGERESIZER=1")

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Image Resizer' OR title == '图片缩小'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "image-resizer window title missing")
    }

    // MARK: - LightSwitch window launch hook（地基⑨ Task 3）

    /// `HANDBAR_OPEN_LIGHTSWITCH=1` opens the standalone LightSwitch window at
    /// launch（与 HANDBAR_OPEN_IMAGERESIZER 对称；XCUITest 无法点菜单栏图标的
    /// 既知限制，钩子绕过该限制；执行环境同既有 UI 套件——owner GUI 会话人工
    /// 验收，只写不跑）。
    func test_launch_hook_opens_lightswitch_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_LIGHTSWITCH"] = "1"
        app.launch()

        // Signature element: the segmented mode picker's options. Segmented
        // controls' AX exposure of segments is unverified (suite is best-effort
        // per the carry-over note) — accept static text OR button forms.
        let dark = app.staticTexts["Dark"]
        let darkZh = app.staticTexts["深色"]
        let darkButton = app.buttons["Dark"]
        let darkButtonZh = app.buttons["深色"]
        XCTAssertTrue(
            waitAnyExistence(of: [dark, darkZh, darkButton, darkButtonZh], timeout: 15),
            "light-switch window did not open via HANDBAR_OPEN_LIGHTSWITCH=1"
        )

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Light Switch' OR title == '深浅色切换'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "light-switch window title missing")
    }

    // MARK: - Hosts window launch hook（地基⑩ Task 4）

    /// `HANDBAR_OPEN_HOSTS=1` opens the standalone Hosts window at launch
    /// （与 HANDBAR_OPEN_LIGHTSWITCH 对称；XCUITest 无法点菜单栏图标的既知
    /// 限制，钩子绕过该限制；执行环境同既有 UI 套件——owner GUI 会话人工
    /// 验收，只写不跑）。
    func test_launch_hook_opens_hosts_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_HOSTS"] = "1"
        app.launch()

        // Signature element: the footer hint line — the hosts window's only
        // static text guaranteed regardless of /etc/hosts content (the entries
        // list empty state depends on the host file). Hedged with the form's
        // Add button (always rendered; disabled-when-empty still exists in AX).
        let hint = app.staticTexts["Comments and blank lines are preserved when saving."]
        let hintZh = app.staticTexts["保存时注释与空行原样保留。"]
        let add = app.buttons["Add"]
        let addZh = app.buttons["添加"]
        XCTAssertTrue(
            waitAnyExistence(of: [hint, hintZh, add, addZh], timeout: 15),
            "hosts window did not open via HANDBAR_OPEN_HOSTS=1"
        )

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Hosts Editor' OR title == 'Hosts 编辑'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "hosts window title missing")
    }

    // MARK: - Mouse Utils window launch hook（Phase 3 ⑪ Task 3）

    /// `HANDBAR_OPEN_MOUSE_UTILS=1` opens the standalone Mouse Utils window at
    /// launch（与 HANDBAR_OPEN_HOSTS 对称；XCUITest 无法点菜单栏图标的既知
    /// 限制，钩子绕过该限制；执行环境同既有 UI 套件——owner GUI 会话人工
    /// 验收，只写不跑）。
    func test_launch_hook_opens_mouseutils_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_MOUSE_UTILS"] = "1"
        app.launch()

        // Signature element: the find button — always rendered (the window
        // content is static: description / button / hotkey hint, P13).
        let find = app.buttons["Find my mouse"]
        let findZh = app.buttons["查找鼠标"]
        XCTAssertTrue(
            waitAnyExistence(of: [find, findZh], timeout: 15),
            "mouse-utils window did not open via HANDBAR_OPEN_MOUSE_UTILS=1"
        )

        // Window title matches the approved spec (en / zh-Hans).
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'Mouse Utils' OR title == '鼠标工具'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "mouse-utils window title missing")
    }

    // MARK: - ZoomIt window launch hook（Phase 3 ⑬ Task 3）

    /// `HANDBAR_OPEN_ZOOMIT=1` opens the standalone ZoomIt window at launch
    /// （与 HANDBAR_OPEN_MOUSE_UTILS 对称；XCUITest 无法点菜单栏图标的既知
    /// 限制，钩子绕过该限制；执行环境同既有 UI 套件——owner GUI 会话人工
    /// 验收，只写不跑）。
    func test_launch_hook_opens_zoomit_window() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launchEnvironment["HANDBAR_OPEN_ZOOMIT"] = "1"
        app.launch()

        // Signature element: the start-zoom button — always rendered (the
        // window content is static: description / button / hotkey hint, P13).
        let start = app.buttons["Start zoom"]
        let startZh = app.buttons["开始放大"]
        XCTAssertTrue(
            waitAnyExistence(of: [start, startZh], timeout: 15),
            "zoomit window did not open via HANDBAR_OPEN_ZOOMIT=1"
        )

        // Window title: brand name ZoomIt is identical in en / zh-Hans —
        // single predicate covers both locales.
        let titled = app.windows
            .matching(NSPredicate(format: "title == 'ZoomIt'"))
            .firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "zoomit window title missing")
    }

    // MARK: - Helpers

    /// Launches the app with English forced (carry-over #1 preference). Because
    /// forcing could not be verified here, assertions elsewhere accept zh too.
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AppleLanguages"] = "(en)"
        app.launch()
        return app
    }

    /// Opens the MenuBarExtra panel by clicking its status item.
    ///
    /// The app uses MenuBarExtra's label-closure initializer (HandyBarApp's
    /// `MenuBarLabelView`, which hosts the HANDBAR_OPEN_UPSCALER launch hook)
    /// and pins the status item's accessibility label to "HandyBar"; an
    /// `accessibilityIdentifier` on the label view isn't guaranteed to
    /// propagate to the status item's AX element, so the item is still located
    /// by its title label (carry-over #2). This lookup remains unverified in
    /// the agent shell — owner GUI acceptance.
    private func openPanel(from app: XCUIApplication) {
        let statusItem = app.menuBars.statusItems
            .matching(NSPredicate(format: "label == 'HandyBar'"))
            .firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 15), "HandyBar status item not found")
        statusItem.click()
    }

    private func waitAnyExistence(of elements: [XCUIElement], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for element in elements where element.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }
}
