# kiririn

kiririn は macOS/iOS 上において、デジタル放送の視聴を行うプログラムの実装を研究する目的で頒布される研究資料です。<br>
本アプリに CAS 処理は含まれていないため、暗号化された放送データを視聴することはできません。<br>
放送視聴機能を利用するには利用者自身が管理する [Chinachu/Mirakurun](https://github.com/Chinachu/Mirakurun) または [l3tnun/EPGStation](https://github.com/l3tnun/EPGStation) が必要です。

## 機能

アプリの主な機能は次のとおりです。

- 放送中の番組の再生 (Mirakurun / EPGStation / HTTP)
- 録画番組の再生 (ローカルファイル / HTTP / EPGStation / KonomiTV / Google Drive)
- 番組表の表示 (Mirakurun / EPGStation 接続時)
- キャプチャ画像の管理
- [プラグイン](#プラグイン)による機能拡張

旧プレイヤー (VLCKit) 選択時に使えるようになる機能は以下のとおりです。

- MPEG2-TS および MMT/TLV の再生
- 字幕の表示 (ARIB-STD-B24, libaribcaption)
- デュアルモノ音声の再マッピング
- 5.1ch 音声の仮想サラウンド化 (sofa)
- 番組情報の表示 (MPEG2-TS / MMT/TLV)
- HDR 表示および BS4K 向け SDR トーンマッピング
- PiP (iOS のみ)
- データ放送の表示 (web-bml, Mahiron 接続時のみ)

新プレイヤー (KirinoPlayer) 選択時に使えるようになる機能は以下のとおりです。<br>
実験的な実装のため、特定のケースでうまく動作しない可能性があります。

- MPEG2-TS および MMT/TLV の再生
- 字幕の表示 (ARIB-STD-B24 / ARIB-STD-B62, libaribcaption)
- デュアルモノ音声の再マッピング
- 5.1ch / 22.2 ch 音声の空間オーディオ化
- 番組情報の表示 (MPEG2-TS / MMT/TLV)
- HDR 表示および BS4K 向け SDR トーンマッピング
- PiP (iOS のみ)
- データ放送の表示 (web-bml, libaribhtml5.js)
- 地上デジタル放送のライブ視聴中に、対応する番組から Hybridcast を起動（データ放送のインターネット接続を許可した場合）
- 放送中の番組の録画
- 放送中の番組の巻き戻し (DVR) と追っかけ再生
- 録画再生中の動的 CM 検知とスキップ (MPEG2-TS のみ)

## 実行方法

> [!NOTE]
> 本アプリを実行すると、一部のログやパフォーマンス情報・クラッシュ情報が Sentry を通じて収集されます。

### macOS

[Releases](https://github.com/ci7lus/kiririn/releases) から最新のリリースをダウンロードできます。<br>
macOS 15.4 (Sequoia) 以上での実行に対応しているはずです。動作確認は 27.2 で行っています。

### iOS

プレリリース版を TestFlight にて配布しています。<br>
TestFlight 参加リンクは [Releases](https://github.com/ci7lus/kiririn/releases) に記載しています。<br>
iOS 18.4 以上での実行に対応しているはずです。動作確認は 27.2 で行っています。

## プラグイン

仕様は [Plugin/README.md](Plugin/README.md) を参照してください。<br>
プラグインには有効な署名が必要です。macOS 版では有効な署名がないプラグインを導入できますが、iOS 版では導入できません。この制限の緩和については検討中です。<br>
サンプル実装は [ci7lus/kiririn-plugins](https://github.com/ci7lus/kiririn-plugins) にあります。

## 開発

Xcodeと[mise](https://mise.jdx.dev/installing-mise.html) 2026.12.5以上が必要です。

```bash
git clone https://github.com/ci7lus/kiririn.git
cd kiririn
mise trust
mise install --locked
./setup.sh
open kiririn.xcodeproj
```

### VLCKit について

VLCKit は[フォーク](https://github.com/neneka/vlckit)して改変したものを使用しています。<br>
`setup.sh` を実行するとダウンロードされます。<br>

### KirinoPlayer について

kiririn をメインターゲットとした実験的な動画プレイヤーです。<br>
[ci7lus/libkirino](https://github.com/ci7lus/libkirino) にて頒布しています。

## 謝辞

本アプリは次のプロジェクトを利用または参考にして実装しています。

- [videolan/vlc](https://github.com/videolan/vlc)
- [videolan/vlckit](https://github.com/videolan/vlckit)
- [xqq/libaribcaption](https://github.com/xqq/libaribcaption)
- [adobe-fonts/source-han-sans](https://github.com/adobe-fonts/source-han-sans)
- [otya128/web-bml](https://github.com/otya128/web-bml)
- [makeding/libaribhtml5](https://github.com/makeding/libaribhtml5)
- [xtne6f/tsreadex](https://github.com/xtne6f/tsreadex)
- [superfashi/FFmpeg](https://github.com/superfashi/FFmpeg)
- [saindriches/FFmpeg](https://github.com/saindriches/FFmpeg)
- [Chinachu/Mirakurun](https://github.com/Chinachu/Mirakurun)
- [l3tnun/EPGStation](https://github.com/l3tnun/EPGStation)
- [tsukumijima/KonomiTV](https://github.com/tsukumijima/KonomiTV)
- [rokoucha/Mahiron](https://github.com/rokoucha/Mahiron)
- [SlashNephy/kotatsu](https://github.com/SlashNephy/kotatsu)

### プロ生ちゃん アプリ開発支援プログラムについて

本アプリは、[プロ生ちゃん アプリ開発支援プログラム](https://kei.pronama.jp/pronama-chan-developer-support-program/)のサポートを受けています。<br>
macOS 版の公証や TestFlight 配布のための各種手続きについてサポートいただいています。

## ライセンス

MPL 2.0

### [web](./web/)

MIT
