<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="Facet App Icon" />
</p>

<h1 align="center">Facet</h1>

<p align="center">
  ランチャー・クリップボード履歴・入力制御・ウィンドウ＆マウス操作・メニューバー整理・システム監視・スリープ防止を 1 つに束ねた、軽量な macOS ネイティブ常駐ユーティリティ
</p>

<p align="center">
  <a href="README.md"><b>日本語</b></a> · <a href="README.en.md">English</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-black?logo=apple" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-brightgreen" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/License-GPLv3-blue" alt="GPLv3 License" />
</p>

---

## コンセプト

普段 Mac で快適さを求めると、ランチャー・クリップボード管理・英かな切替・マウススクロール補正・メニューバー収納・システム監視・スリープ防止と、**5〜8 個もの常駐アプリ**が並列で動くことになりがちです。  
Facet はそれらを **1 プロセス・外部 Swift パッケージ依存ゼロ・画面収録権限不要** のネイティブアプリ（Swift / AppKit + SwiftUI）に統合し、権限管理・ショートカット競合・待機時消費電力をまとめて抑えることを目指しています。

---

## 主な機能

### 1. クイックランチャー ＆ クリップボード履歴
- **省電力アプリランチャー**（`⌥ Space` / `⌘ Space` / `⌃ Space`）：
  - `kqueue` 監視によるアプリインデックスで待機時 CPU をほぼゼロに維持
  - 頻出度・直近利用（Alfred 風の frecency / query-latch）によるランキング
  - システム設定の各項目も検索対象に含めることが可能
  - 起動時の英字入力への自動切替（閉じたら元の入力ソースへ復元）
  - ウィンドウサイズ・横幅・表示件数のカスタマイズ、`⌘ ,` でランチャー設定を即オープン
- **Spotlight ファイル検索**：入力時のみ OS の `MDQuery` を非同期で呼び出し、先頭 `Space` でファイル検索モードへ即切替
- **クリップボード履歴**：`cb` 入力や直接ショートカット（`⌥ ⇧ V` / `⌘ ⇧ V`）から呼び出し・自動ペースト。スリープ中は監視を停止し、パスワード管理アプリ等の秘匿項目は自動で除外
- **実競合ベースのショートカット警告**：macOS の `AppleSymbolicHotKeys`（Spotlight・入力ソース切替など）や起動中の Alfred / Raycast の設定と照合し、実際にぶつかっているときだけ警告を表示

### 2. キー割当・英数／かな切替・フォースタッチ
- **Fn 不要のファンクションキー単押し割当**（`hidutil` 連携）：
  - `F4`：任意アプリの起動／前面化
  - `F6`：ライトモード / ダークモード切替
  - `F7` / `F9`：キーボードバックライト暗く / 明るく（純正 HUD 付き）
  - キーレコーダーで任意のキー割当を追加・編集可能
- **左右 Command 単押しで英数／かな切替（英かな統合）**：他キーやマウス操作併用時は自動キャンセル。左右入れ替え・単押し判定時間（ms）の調整に対応
- **3本指フォースタッチ**：トラックパッドの Stage 2 押し込みでスクリーンセーバー開始・画面ロック・外観切替・スリープ防止切替などを実行（触覚フィードバック付き）

### 3. ウィンドウ操作 ＆ 外付けマウス制御
- **修飾キー＋ホバー移動でウィンドウ操作（クリック不要）**：
  - `Ctrl` を押しながらマウス移動でウィンドウ移動
  - `Option` を押しながらマウス移動で 9 分割エリア判定によるリサイズ
- **外付けマウス専用スクロール制御**（トラックパッドの挙動はそのまま維持）：
  - **行単位（デフォルト）** / **ピクセル単位** / **倍率（OS 標準）** の 3 モード＋方向反転
  - 外付けマウスの左右スクロールで仮想デスクトップ（Spaces）を左右移動（クールダウン調整可）

### 4. メニューバー表示 ＆ アイコン収納
- **3 つの表示モード**（`⌘ + ドラッグ` 位置を記憶）：
  - **非表示**：メニューバーを占有せず、ランチャー等から設定画面を前面表示
  - **単一アイコン**：ひし形 4 枚のミニマルアイコン（スリープ防止 ON 時は緑色に変化）
  - **拡張モード**：CPU / GPU / RAM の状態バーのみを表示
- **選択式メニューバーアイコン収納**：画面収録権限不要・ノッチ付き Mac 対応。サードパーティ製と macOS 標準アイコンを分けて個別に収納／復元可能

### 5. システム監視 ＆ スリープ防止
- **コンパクトなクリックポップオーバー**：CPU / GPU / メモリバー、残り時間＆消費勾配サマリー、過去 24 時間のバッテリー残量＆画面オン使用状況グラフを表示
- **詳細な監視タブ**：パフォーマンス（メモリ圧力・アプリ別消費電力）とバッテリー（残量推移・消費率・スリープ診断）を収録
- **スリープ防止（Anti-Sleep）**：無操作スリープ・ふた閉じスリープを防止（画面消灯は許可、異常終了時の自動復元ヘルパー監視付き）

---

## 既存常駐アプリとの対応

| 領域 | Facet が置き換え・統合する定番アプリの例 |
| :--- | :--- |
| ランチャー / クリップボード | Alfred / Raycast / Maccy |
| キー割当 / 英かな | ⌘英かな / Karabiner-Elements（基本用途） |
| ジェスチャ / ウィンドウ | BetterTouchTool（基本用途） |
| マウススクロール | LinearMouse / Mos |
| メニューバー整理 | Ice / Bartender |
| システム監視 | Stats / iStat Menus |
| スリープ防止 | Amphetamine / KeepingYouAwake |

---

## 動作環境・必要な権限

- **OS**：macOS 14.0 以降（Apple Silicon 検証済み）
- **開発環境**：Swift 5.9+ / Command Line Tools（外部 Swift パッケージ依存ゼロ）
- **必要な権限**：**アクセシビリティ**（画面収録権限は不要）

> `MenuDrawer` / `BetterTouchTool` / `LinearMouse` が同時起動している場合は、アイコン収納や入力制御が干渉する可能性があります。設定画面上部の案内から終了してご使用ください。

---

## ビルド・テスト・インストール

```sh
# 単体テスト実行
swift run FacetTests

# リリースビルド（build/Facet.app を生成）
./scripts/build.sh

# /Applications/Facet.app へインストール＆起動（ローカル残存バンドルを自動削除）
./scripts/install.sh
```

`build.sh` は `git` のコミット数と短縮ハッシュを `CFBundleVersion` に自動刻印し、ローカル固定証明書（`MenuDrawer Local Signing`）があればそれで署名します（見つからない場合はアドホック署名）。

---

## 構成

```text
Sources/
├── Facet/          # AppKit / SwiftUI アプリ本体（UI, Input, Launcher, Drawer, Power）
├── FacetCore/      # 設定モデル・英かなステートマシン・スクロール・リサイズ・ランチャーロジック
├── MonitorCore/    # CPU / GPU / メモリ / バッテリー・Powerlog 解析・スリープ診断
├── AntiSleepCore/  # スリープ防止セッション管理・異常終了復元スイッチ
├── CMetrics/       # IOKit / Mach 系の低レイヤーメトリクス取得
├── CMultitouch/    # トラックパッド マルチタッチ／フォースタッチ連携
└── FacetTests/     # 単体テスト実行ターゲット
```

---

## ライセンス

[GNU General Public License v3.0](LICENSE)（サードパーティ表記・利用条件は [THIRD_PARTY.md](THIRD_PARTY.md) を参照してください）。
