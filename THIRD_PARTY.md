# サードパーティおよびライセンス表記

## Ice (GNU GPL v3.0)
`Sources/Facet/Drawer/ItemTransport.swift` および `Sources/Facet/Drawer/IconMover.swift` は、Jordan Baird 氏ほかの [Ice](https://github.com/jordanbaird/Ice)（commit `11edd39115f3f43a83ae114b5348df6a0e1741cf`）におけるメニューバー項目移動の仕組みをベースに整理・統合したものです。ライセンス全文は `LICENSE` および `THIRD_PARTY/Ice-GPL-3.0.txt` に同梱しています。

## その他の着想・統合元
- ウィンドウ移動・リサイズ、スクロール制御、単押しIME切替、メニューバー監視・スリープ防止の各要素を単一の Swift ネイティブ常駐アプリとして再構成しています。
