import Foundation
import CoreGraphics
import FacetCore

func runInputAndConfigTests() throws {
    do {
        var detector = ForcePress()
        let config = ForceTouchConfig()
        func press(_ time: Double, _ stage: Int = 2, _ pressure: Double = 0) -> CuratedAction? {
            detector.press(stage: stage, pressure: pressure, config: config, now: time)
        }
        detector.touch(2, config: config, now: 0)
        check(press(0) == nil, "2本指では発火しない")
        detector.touch(3, config: config, now: 1)
        check(press(1) == .startScreenSaver, "第2段階の開始時に発火")
        check(press(3) == nil, "長押し中は再発火しない")
        _ = press(4, 0)
        check(press(5, 1, 0.95) == nil && press(5.15, 1, 0.95) == .startScreenSaver, "強い第1段階の持続")
        detector.touch(0, config: config, now: 6)
        detector.touch(3, config: config, now: 6)
        check(press(6) == nil && press(7) != nil, "押し直しのクールダウン")
        detector.touch(3, config: config, now: 9)
        detector.touch(0, config: config, now: 9.01)
        detector.touch(2, config: config, now: 9.02)
        check(press(9.03) == nil, "完全に離した後の二本指を前の三本指と混同しない")
        detector.touch(3, config: config, now: 10)
        detector.touch(2, config: config, now: 10.05)
        check(press(10.06) != nil, "押し込み時に一瞬だけ指が浮いても検出")

        // Edge-only candidate gating: 2-finger scrolling must never qualify as Force Touch candidate
        var cand = ForcePress()
        cand.touch(2, config: config, now: 20.0)
        check(!cand.isCandidate(config: config, now: 20.01), "通常の2本指スクロールは候補外")
        cand.touch(3, config: config, now: 21.0)
        check(cand.isCandidate(config: config, now: 21.5), "3本指保持中は候補内")
        cand.touch(2, config: config, now: 22.0)
        check(cand.isCandidate(config: config, now: 22.10), "3本指離脱直後(0.22s以内)はグレース候補内")
        check(!cand.isCandidate(config: config, now: 22.30), "グレース期間経過後は候補外")
    }
    do {
        var policy = ServicePolicy()
        check(policy.handle(.screenOff) == .pause && policy.handle(.sleeping) == .unchanged, "消灯後に重複停止しない")
        check(policy.handle(.awake) == .unchanged && policy.cadence(live: true, expanded: true, battery: true) == nil, "画面が消えたままの復帰では計測しない")
        check(policy.handle(.screenOn) == .resume && policy.handle(.screenOn) == .unchanged, "一度だけ再開")
        check(policy.handle(.sleeping) == .pause && policy.handle(.screenOn) == .unchanged && policy.handle(.awake) == .resume, "通知順序の逆転")
        check(policy.cadence(live: false, expanded: false, battery: false)?.seconds == 300, "待機中は5分間隔")
        check(policy.cadence(live: false, expanded: true, battery: false)?.seconds == 5
            && policy.cadence(live: false, expanded: true, battery: false, idle: true)?.seconds == 30, "拡張モードは無操作中だけ間隔を延ばす")
        check(policy.cadence(live: true, expanded: true, battery: false, idle: true)?.seconds == 2
            && policy.cadence(live: false, expanded: true, battery: true, idle: true)?.seconds == 10, "表示中の画面は無操作でも更新を続ける")
        let before = AppConfig()
        var config = before
        config.launcher.maxVisibleResults += 1
        let diff = ConfigChanges(before, config)
        check(diff.launcher && !diff.input && !diff.forceTouch, "表示件数変更では入力監視を再構築しない")
    }

    // 1. EikanaStateMachine tests
    do {
        let sm = EikanaStateMachine()
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 1.0, maxTapDuration: 0.4) == nil, "Left Cmd press returns nil")
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 1.12, maxTapDuration: 0.4) == .eisu, "Left Cmd quick release -> eisu")

        check(sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: true, otherModifiersPresent: false, now: 2.0, maxTapDuration: 0.4) == nil, "Right Cmd press returns nil")
        check(sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: false, otherModifiersPresent: false, now: 2.10, maxTapDuration: 0.4) == .kana, "Right Cmd quick release -> kana")

        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 3.0, maxTapDuration: 0.4)
        sm.cancelCurrentTap()
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 3.1, maxTapDuration: 0.4) == nil, "Cmd+Key cancels tap")

        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 4.0, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 4.6, maxTapDuration: 0.4) == nil, "Long hold cancels tap")

        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 5.0, maxTapDuration: 0.4, swapLeftRight: true)
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 5.05, maxTapDuration: 0.4, swapLeftRight: true) == .kana, "Swapped Left Cmd -> kana")

        // Holding both Command keys then releasing one must not re-arm a tap candidate
        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 6.0, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: true, otherModifiersPresent: false, now: 6.02, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: true, otherModifiersPresent: false, now: 6.05, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 6.08, maxTapDuration: 0.4) == nil, "Both Cmd keys pressed together never re-arm on partial release")

        // Regression (#49): normal typing/click/scroll calls cancelCurrentTap() while idle;
        // the very first Command tap afterwards must still fire on the 1st press (never require 2 presses).
        sm.cancelCurrentTap()
        sm.cancelCurrentTap()
        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 7.0, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 7.08, maxTapDuration: 0.4) == .eisu, "Left Cmd fires on first tap immediately after idle cancelCurrentTap()")
        sm.cancelCurrentTap()
        _ = sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: true, otherModifiersPresent: false, now: 7.5, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: false, otherModifiersPresent: false, now: 7.58, maxTapDuration: 0.4) == .kana, "Right Cmd fires on first tap immediately after idle cancelCurrentTap()")

        // Standalone Shift press/release or Cmd+Shift releasing Cmd first must never poison the next Command tap.
        _ = sm.handleFlagsChanged(keyCode: 56, commandFlagPresent: false, otherModifiersPresent: true, now: 8.0, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 56, commandFlagPresent: false, otherModifiersPresent: false, now: 8.05, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 8.1, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 8.16, maxTapDuration: 0.4) == .eisu, "First Cmd tap fires after standalone Shift press/release")

        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 9.0, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 56, commandFlagPresent: true, otherModifiersPresent: true, now: 9.02, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: true, now: 9.05, maxTapDuration: 0.4) == nil, "Cmd+Shift releasing Cmd first cancels tap")
        _ = sm.handleFlagsChanged(keyCode: 56, commandFlagPresent: false, otherModifiersPresent: false, now: 9.08, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: true, otherModifiersPresent: false, now: 9.2, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: false, otherModifiersPresent: false, now: 9.26, maxTapDuration: 0.4) == .kana, "First Cmd tap fires after Cmd+Shift released Cmd first")

        // Cmd+Shift releasing Shift first while still holding Cmd must NOT fire on final Cmd release.
        _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 10.0, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 56, commandFlagPresent: true, otherModifiersPresent: true, now: 10.02, maxTapDuration: 0.4)
        _ = sm.handleFlagsChanged(keyCode: 56, commandFlagPresent: true, otherModifiersPresent: false, now: 10.05, maxTapDuration: 0.4)
        check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 10.08, maxTapDuration: 0.4) == nil, "Cmd+Shift releasing Shift first does not fire on Cmd release")
    }

    // 2. WindowResizeGeometry tests
    do {
        let win = CGRect(x: 100, y: 100, width: 600, height: 400)
        check(ResizeAnchor.detect(cursor: CGPoint(x: 120, y: 120), in: win) == ResizeAnchor(horizontal: .left, vertical: .top), "Top-left zone detected")
        check(ResizeAnchor.detect(cursor: CGPoint(x: 680, y: 480), in: win) == ResizeAnchor(horizontal: .right, vertical: .bottom), "Bottom-right zone detected")
        check(ResizeAnchor.detect(cursor: CGPoint(x: 400, y: 300), in: win) == ResizeAnchor(horizontal: .right, vertical: .bottom), "Center zone defaults to bottom-right")

        let resizedTL = WindowResizeGeometry.resizedFrame(initial: win, anchor: ResizeAnchor(horizontal: .left, vertical: .top), delta: CGSize(width: 50, height: 40))
        check(resizedTL == CGRect(x: 150, y: 140, width: 550, height: 360), "Top-left drag shrinks preserving bottom-right")

        let clamped = WindowResizeGeometry.resizedFrame(initial: win, anchor: ResizeAnchor(horizontal: .left, vertical: .top), delta: CGSize(width: 900, height: 900))
        check(clamped.width == 180 && clamped.height == 120 && clamped.maxX == win.maxX && clamped.maxY == win.maxY, "Min size clamp keeps opposite edge fixed")

        let tiny = CGRect(x: 50, y: 50, width: 100, height: 80)
        let tinyResized = WindowResizeGeometry.resizedFrame(initial: tiny, anchor: ResizeAnchor(horizontal: .right, vertical: .bottom), delta: CGSize(width: 1, height: 1))
        check(tinyResized.width == 101 && tinyResized.height == 81, "Sub-minimum window does not snap outward on 1pt drag")
    }

    // 3. ScrollProcessor tests (LinearMouse 3 modes + Horizontal Spaces)
    do {
        let sp = ScrollProcessor()
        var cfg = ScrollConfig()
        check(cfg.scrollUnitMode == .byLines && cfg.scrollLines == 3.0, "Default scroll mode is By Lines (3 lines)")

        let tp = sp.process(isContinuousTrackpad: true, deltaY: -5, deltaX: 12, now: 1.0, config: cfg)
        check(!tp.consumeEvent && tp.trigger == .none && tp.verticalDelta == -5 && tp.horizontalDelta == 12, "Trackpad passes through untouched")

        let mvLines = sp.process(isContinuousTrackpad: false, deltaY: 1, deltaX: 0, now: 1.1, config: cfg)
        check(!mvLines.consumeEvent && mvLines.unitMode == .byLines && mvLines.verticalDelta == -3.0, "By Lines mode produces -3 lines")

        check(ScrollProcessor.isGeckoBundleID("app.zen-browser.zen"), "Zen Browser detected as Gecko")
        check(ScrollProcessor.isGeckoBundleID("org.mozilla.firefox"), "Firefox detected as Gecko")
        check(!ScrollProcessor.isGeckoBundleID("com.apple.Safari"), "Safari not detected as Gecko")
        let mvGecko = sp.process(isContinuousTrackpad: false, deltaY: 1, deltaX: 0, now: 1.15, config: cfg, targetIsGecko: true)
        check(!mvGecko.consumeEvent && mvGecko.unitMode == .byPixels && mvGecko.verticalDelta == -72.0, "Gecko adapts 3 lines -> -72 px continuous")

        cfg.scrollUnitMode = .byPixels
        cfg.scrollPixels = 40.0
        let mvPx = sp.process(isContinuousTrackpad: false, deltaY: 1, deltaX: 0, now: 1.2, config: cfg)
        check(!mvPx.consumeEvent && mvPx.unitMode == .byPixels && mvPx.verticalDelta == -40.0, "By Pixels mode produces -40 px")

        cfg.scrollUnitMode = .multiplier
        cfg.mouseScrollSpeed = 2.0
        let mvMul = sp.process(isContinuousTrackpad: false, deltaY: 2, deltaX: 0, now: 1.3, config: cfg)
        check(!mvMul.consumeEvent && mvMul.unitMode == .multiplier && mvMul.verticalDelta == -4.0, "Multiplier mode scales delta")

        let h1 = sp.process(isContinuousTrackpad: false, deltaY: 0, deltaX: -1, now: 2.0, config: cfg)
        check(h1.consumeEvent && h1.trigger == .switchSpaceRight, "Horizontal tilt triggers Space Right")
        let h2 = sp.process(isContinuousTrackpad: false, deltaY: 0, deltaX: -1, now: 2.1, config: cfg)
        check(h2.consumeEvent && h2.trigger == .none, "Horizontal tilt debounced inside cooldown")
        let h3 = sp.process(isContinuousTrackpad: false, deltaY: 0, deltaX: 1, now: 2.5, config: cfg)
        check(h3.consumeEvent && h3.trigger == .switchSpaceLeft, "Horizontal tilt fires again after cooldown")

        let hModified = sp.process(isContinuousTrackpad: false, deltaY: 0, deltaX: -1, now: 3.5, config: cfg, allowHorizontalSpaceSwitch: false)
        check(!hModified.consumeEvent && hModified.trigger == .none, "Modified horizontal scroll (Shift+wheel) bypasses Space switch")
    }

    // 4. AppConfig Codable & Defaults tests
    do {
        let def = AppConfig()
        check(def.keyBindings.count == 4, "Default 4 key bindings (F4, F6, F7, F9)")
        let encoded = try JSONEncoder().encode(def)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: encoded)
        check(decoded == def, "AppConfig round-trips cleanly via JSON")

        // Corrupt config recovery: load backs up corrupt payload and unlocks future saves
        // 名前を固定する。毎回変えると、消去後も空の設定ファイルが実行のたびに残る。
        let suiteName = "dev.tndd.Facet.test.config"
        if let suite = UserDefaults(suiteName: suiteName) {
            suite.removePersistentDomain(forName: suiteName)
            defer { suite.removePersistentDomain(forName: suiteName) }
            suite.set(Data("corrupt-json".utf8), forKey: "facet.appConfig.v1")
            let fallback = ConfigStore.load(from: suite)
            check(fallback.menuBarMode == .singleIcon && fallback.keyBindings.count == 4, "Corrupt config falls back to defaults")
            check(suite.data(forKey: "facet.appConfig.v1.corruptBackup") == Data("corrupt-json".utf8), "Corrupt config is backed up before clearing")
            check(ConfigStore.recoveredItems(in: suite) == [""], "Whole-config recovery is reported")
            ConfigStore.acknowledgeRecovery(in: suite)
            var updated = fallback
            updated.menuBarMode = .expanded
            check(ConfigStore.save(updated, to: suite), "ConfigStore saves cleanly after corrupt backup")
            check(ConfigStore.load(from: suite).menuBarMode == .expanded, "Saved config persists after recovery")
        }

        // 解釈できない項目があっても、他の設定は残す。
        if let suite = UserDefaults(suiteName: suiteName) {
            suite.removePersistentDomain(forName: suiteName)
            defer { suite.removePersistentDomain(forName: suiteName) }
            var custom = AppConfig()
            custom.menuBarMode = .expanded
            custom.eikana.maxTapDurationMs = 250
            custom.scroll.scrollLines = 7
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(custom)) as! [String: Any]
            var rules = json["keyBindings"] as! [[String: Any]]
            rules[0]["action"] = ["actionFromNewerVersion": [String: Any]()]
            json["keyBindings"] = rules
            var scroll = json["scroll"] as! [String: Any]
            scroll["scrollUnitMode"] = "byMagic"
            json["scroll"] = scroll
            json["windowControl"] = "broken"
            let raw = try JSONSerialization.data(withJSONObject: json)
            suite.set(raw, forKey: "facet.appConfig.v1")

            let readOnly = ConfigStore.load(from: suite, recoverOnFailure: false)
            check(readOnly.eikana.maxTapDurationMs == 250 && suite.data(forKey: "facet.appConfig.v1") == raw,
                  "Read-only partial load leaves the source untouched")

            let loaded = ConfigStore.load(from: suite)
            check(loaded.menuBarMode == .expanded && loaded.eikana.maxTapDurationMs == 250 && loaded.scroll.scrollLines == 7,
                  "Readable settings survive a partial failure")
            check(loaded.keyBindings == Array(custom.keyBindings.dropFirst()), "Only the unreadable key rule is dropped")
            check(loaded.scroll.scrollUnitMode == .byLines && loaded.windowControl == WindowControlConfig(),
                  "Unreadable field and section fall back to defaults")
            check(Set(ConfigStore.recoveredItems(in: suite)) == ["keyBindings", "scroll.scrollUnitMode", "windowControl"],
                  "Recovered items are reported")
            check(suite.data(forKey: ConfigStore.corruptBackupKey) == raw, "Original payload is backed up")
            ConfigStore.acknowledgeRecovery(in: suite)
            _ = ConfigStore.load(from: suite)
            check(ConfigStore.recoveredItems(in: suite).isEmpty, "Cleaned config is not reported again")
        }

        // Read-only load (used by Staging seeding from production suite) must never mutate or delete source defaults.
        let roSuiteName = "dev.tndd.Facet.test.config.ro"
        if let roSuite = UserDefaults(suiteName: roSuiteName) {
            roSuite.removePersistentDomain(forName: roSuiteName)
            defer { roSuite.removePersistentDomain(forName: roSuiteName) }
            let raw = Data("corrupt-prod".utf8)
            roSuite.set(raw, forKey: "facet.appConfig.v1")
            _ = ConfigStore.load(from: roSuite, recoverOnFailure: false)
            check(roSuite.data(forKey: "facet.appConfig.v1") == raw && roSuite.object(forKey: "facet.appConfig.v1.corruptBackup") == nil,
                  "Read-only ConfigStore.load leaves source UserDefaults untouched on decode failure")
        }
    }
}
