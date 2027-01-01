import Foundation
import FacetCore

func runSoundTests() throws {
    var config = SoundConfig()
    let music = AudioAppState(id: "music", processIDs: [12, 11], isPlaying: true)
    let chat = AudioAppState(id: "chat", processIDs: [20], isPlaying: true)
    func plan(_ apps: [AudioAppState], own: [UInt32] = [99]) -> [TapSpec] {
        TapPlanner.plan(config: config, apps: apps, defaultOutputUID: "speaker",
                        availableOutputUIDs: ["speaker", "phones"], ownProcessIDs: own)
    }

    config.update(app: "music", name: "Music") { $0.volume = 0.5 }
    check(plan([music, chat]).isEmpty, "サウンド機能がオフならタップしない")
    config.enabled = true
    check(plan([music, chat]).map(\.key) == ["music"], "調整したアプリだけをタップする")
    check(plan([music]).first?.target == .processes([11, 12]), "アプリの全プロセスをまとめる")
    check(plan([AudioAppState(id: "music", processIDs: [11], isPlaying: false)]).isEmpty, "鳴っていないアプリはタップしない")

    config.eqEnabled = true
    check(plan([music, chat]).count == 1, "フラットなイコライザでは全体をタップしない")
    config.gains = Equalizer.builtInPresets[1].gains
    let withRest = plan([music, chat])
    check(withRest.map(\.key) == ["music", TapPlanner.restKey], "全体のイコライザは残りの音をまとめてタップする")
    check(withRest.last?.target == .allExcept([11, 12, 99]), "調整済みのアプリと自分は全体タップから外す")
    check(withRest.first?.parameters.gains == config.gains, "個別指定がないアプリは全体のイコライザに従う")
    check(plan([music]).map(\.key) == ["music"], "他に鳴る音がなければ全体タップは作らない")
    check(plan([chat], own: []).isEmpty, "自分を除外できないときは全体タップを作らない")


    // 音声入力の起動音は短く、鳴ってからタップを作ると聞こえないため、OS の経路のままにする。
    let speech = AudioAppState(id: "/System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd",
                               processIDs: [40], isPlaying: true)
    check(plan([speech]).isEmpty, "起動音だけなら全体タップを作らない")
    check(plan([chat, speech]).last?.target == .allExcept([40, 99]), "起動音は全体タップから外す")
    let idleSpeech = AudioAppState(id: speech.id, processIDs: [40], isPlaying: false)
    check(plan([chat, idleSpeech]).last?.target == plan([chat, speech]).last?.target, "鳴る前後で全体タップを作り直さない")

    let dictation = AudioAppState(id: "com.apple.inputmethod.ironwood", processIDs: [41], isPlaying: true)
    check(plan([dictation]).isEmpty, "音声入力本体の音だけなら全体タップを作らない")
    check(plan([chat, dictation]).last?.target == .allExcept([41, 99]), "音声入力本体は全体タップから外す")

    config.update(app: "music", name: "Music") { $0.presetID = "voice"; $0.muted = true }
    check(plan([music]).first?.parameters == TapParameters(volume: 0, gains: Equalizer.builtInPresets[2].gains), "ミュートと個別プリセット")
    config.update(app: "music", name: "Music") { $0 = AppSoundSetting(id: "music", name: "Music", outputDeviceUID: "gone") }
    check(plan([music]).map(\.key) == [TapPlanner.restKey], "外れた出力先は既定の出力先として扱う")
    config.update(app: "music", name: "Music") { $0.outputDeviceUID = "phones" }
    check(plan([music]).first?.outputUID == "phones", "指定した出力先へ流す")

    config.update(app: "music", name: "Music") { $0.outputDeviceUID = nil }

    // 自分で別の出力先を選んでいるアプリの音を、既定の出力先へ移さない。
    func call(_ outputs: Set<String>, playing: Bool = true) -> AudioAppState {
        AudioAppState(id: "call", processIDs: [30], isPlaying: playing, outputUIDs: outputs)
    }
    let routed = plan([chat, call(["phones"])])
    check(routed.map(\.key) == ["call", TapPlanner.restKey] && routed.first?.outputUID == "phones", "全体のイコライザでも自分の出力先のまま")
    check(routed.last?.target == .allExcept([30, 99]), "別の出力先のアプリは全体のタップから外す")
    check(plan([chat, call(["phones"], playing: false)]).map(\.target) == [.allExcept([30, 99])], "停止中も外しておく")
    check(plan([chat, call(["speaker"])]).map(\.key) == [TapPlanner.restKey], "既定の出力先なら全体に含める")
    check(plan([chat, call(["speaker", "phones"])]).map(\.target) == [.allExcept([30, 99])], "複数の装置へ出すアプリは加工しない")
    check(plan([chat, call(["gone"])]).map(\.key) == [TapPlanner.restKey], "外れた装置は既定とみなす")
    config.update(app: "call", name: "Call") { $0.volume = 0.5 }
    check(plan([call(["phones"])]).first?.outputUID == "phones", "音量を変えても出力先は変えない")
    config.update(app: "call", name: "Call") { $0.outputDeviceUID = "speaker"; $0.volume = 1 }
    check(plan([call(["phones"])]).first?.outputUID == "speaker", "利用者の指定はアプリの選択より優先する")
    config.update(app: "call", name: "Call") { $0.outputDeviceUID = nil }
    let bundled = TapPlanner.plan(config: config, apps: [call(["speaker", "phones"])], defaultOutputUID: "multi",
                                  defaultSubOutputUIDs: ["speaker", "phones"], availableOutputUIDs: ["multi", "speaker", "phones"], ownProcessIDs: [99])
    check(bundled.map(\.outputUID) == ["multi"], "束ねた装置が既定なら、中身の装置も既定とみなす")
    check(config.apps.isEmpty, "初期状態に戻したアプリは保存しない")
    config.update(app: "music", name: "Music") { $0.volume = 9 }
    check(config.apps.first?.volume == AppSoundSetting.maxVolume, "音量は上限で丸める")

    config.update(app: "chat", name: "Chat") { $0.volume = 0.5 }
    config.update(app: "music", name: "Music") { $0.volume = 0.7 }
    check(config.apps.map(\.id) == ["music", "chat"], "調整しても並びは変わらない")
    config.update(app: "chat", name: "Chat") { $0.volume = 1 }

    var grace = PlaybackGrace(duration: 5)
    let begin = Date(timeIntervalSince1970: 0)
    check(grace.update(running: ["music"], at: begin) == ["music"] && !grace.isWaiting, "鳴っている間は待たない")
    check(grace.update(running: [], at: begin + 600) == ["music"] && grace.isWaiting, "長く鳴ったあとの停止にも猶予がある")
    check(grace.update(running: [], at: begin + 604) == ["music"], "猶予は止まった時刻から数える")
    check(grace.update(running: [], at: begin + 606).isEmpty && !grace.isWaiting, "猶予が過ぎたら停止とみなす")

    let broken = Data(#"{"customPresets":[{"id":"x","name":"短い","gains":[99,1]}],"selectedPresetID":"x"}"#.utf8)
    var restored = (try? JSONDecoder().decode(SoundConfig.self, from: broken)) ?? SoundConfig()
    restored.revertPreset()
    check(restored.selectedPresetID == "x" && restored.gains == [12, 1, 0, 0, 0, 0, 0, 0, 0, 0], "保存済みプリセットの帯域数と範囲をそろえる")

    config = SoundConfig()
    config.createPreset()
    let mine = config.selectedPresetID!
    check(!config.hasUnsavedChanges, "新規プリセットを選ぶ")
    config.gains[0] = 3
    config.draftName = "  夜用 "
    check(config.hasUnsavedChanges && config.selectedPreset?.gains == Equalizer.flat, "保存前は元の値を保つ")
    config.saveSelectedPreset()
    check(!config.hasUnsavedChanges && config.selectedPreset?.name == "夜用" && config.selectedPreset?.gains.first == 3, "名前と調整をまとめて保存する")
    config.draftName = "   "
    config.saveSelectedPreset()
    check(config.selectedPreset?.name == "夜用", "空の名前で上書きしない")
    config.revertPreset()
    config.savePresetAsCopy()
    check(config.selectedPreset?.name == "夜用 のコピー", "変更のない名前にはコピーを付ける")
    config.removePreset(id: config.selectedPresetID!)

    let original = Equalizer.builtInPresets[1]
    config.selectPreset(id: original.id)
    config.gains[0] = 10
    config.draftName = "夜用"
    config.eqEnabled = false
    config.selectPreset(id: original.id)
    check(config.eqEnabled && config.gains[0] == 10 && config.draftName == "夜用", "再選択や再有効化で下書きを消さない")
    let draft = config
    config.selectPreset(id: "voice")
    config.createPreset()
    check(config == draft, "破棄の承認なしで切り替えや追加をしない")
    config = try JSONDecoder().decode(SoundConfig.self, from: JSONEncoder().encode(draft))
    check(config == draft, "下書きを読み戻せる")
    config.savePresetAsCopy()
    check(config.preset(id: original.id) == original && config.selectedPreset?.name == "夜用 2" && config.gains[0] == 10, "別名保存は元を変えず、重複に番号を付ける")
    config = draft
    config.revertPreset()
    check(config.gains == original.gains && config.draftName == nil && !config.hasUnsavedChanges, "名前と値をまとめて戻す")
    config.draftName = "重低音"
    check(config.hasUnsavedChanges, "名前だけでも未保存")
    config.selectPreset(id: "voice", discardingChanges: true)
    check(config.selectedPresetID == "voice" && !config.hasUnsavedChanges, "明示的な破棄で移動する")
    config.selectPreset(id: original.id)
    config.gains[9] = -6
    config.draftName = "重低音"
    config.saveSelectedPreset()
    check(config.isModifiedBuiltIn(id: original.id) && config.presets.map(\.id)[1] == original.id, "標準プリセットは同じ位置で書き換える")
    check(config.presets.count == Equalizer.builtInPresets.count + 1, "書き換えた標準プリセットを重ねて並べない")
    let reloaded = try JSONDecoder().decode(SoundConfig.self, from: JSONEncoder().encode(config))
    check(reloaded == config, "書き換えと選択を読み戻せる")
    config.removePreset(id: original.id)
    check(config.selectedPreset == original && config.gains == original.gains, "標準プリセットを初期状態に戻す")

    config.update(app: "chat", name: "Chat") { $0.presetID = mine }
    config.removePreset(id: mine)
    check(config.setting(for: "chat") == nil, "削除したプリセットの指定は解除する")

    let legacy = try JSONDecoder().decode(SoundConfig.self, from: Data(#"{"gains":[5,6,4,2,0,0,0,0,0,0]}"#.utf8))
    check(legacy.selectedPresetID == "bass", "以前の設定は一致するプリセットを選んでいたとみなす")

    let decoded = try JSONDecoder().decode(SoundConfig.self, from: Data(#"{"enabled":true,"gains":[99,-99],"apps":[{"id":"a","volume":"x"},{"id":""}]}"#.utf8))
    check(decoded.enabled && decoded.gains == [12, -12, 0, 0, 0, 0, 0, 0, 0, 0], "帯域数と範囲をそろえて読む")
    check(decoded.apps.map(\.id) == ["a"] && decoded.apps.first?.volume == 1, "壊れた値は初期値にする")
    let restored = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(AppConfig()))
    check(restored.sound == SoundConfig(), "設定を保存して読み戻せる")

    check(AudioAppIdentity.outermostAppBundlePath("/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
          == "/Applications/Google Chrome.app", "ヘルパーは外側のアプリにまとめる")
    check(AudioAppIdentity.outermostAppBundlePath("/usr/sbin/coreaudiod") == nil, "アプリでないプロセス")

    let band = BiquadCoefficients.peaking(frequency: 1000, gainDB: 6, sampleRate: 48_000)
    check(abs(band.magnitudeDB(frequency: 1000, sampleRate: 48_000) - 6) < 0.05, "中心周波数で指定の増幅になる")
    check(abs(band.magnitudeDB(frequency: 50, sampleRate: 48_000)) < 0.2, "離れた帯域は変えない")
    check(BiquadCoefficients.peaking(frequency: 16_000, gainDB: 6, sampleRate: 32_000) == BiquadCoefficients(), "ナイキスト付近は素通し")

    func render(_ parameters: TapParameters, input: Float) -> [Float] {
        let renderer = SoundRenderer(sampleRate: 48_000)
        renderer.set(parameters)
        var left = [Float](repeating: input, count: 64), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                renderer.render(left: l.baseAddress!, right: r.baseAddress!, frames: 64)
            }
        }
        return left
    }
    check(render(TapParameters(volume: 1, gains: Equalizer.flat), input: 0.95).allSatisfy { $0 == 0.95 }, "加工なしなら信号を変えない")
    check(render(TapParameters(volume: 0.5, gains: Equalizer.flat), input: 0.8).allSatisfy { abs($0 - 0.4) < 0.0001 }, "音量を適用する")
    check(render(TapParameters(volume: 1.5, gains: Equalizer.flat), input: 0.9).allSatisfy { $0 > 0.9 && $0 <= 1 }, "増幅しても上限を超えない")
    check(SoundRenderer.softLimit(-4) >= -1, "負側も抑える")
}
