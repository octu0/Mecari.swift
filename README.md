# Mecari.swift

[google/mecari](https://github.com/google/mecari) の日本語発音・読み・点字読み・ピッチアクセント・外来語かな変換・文字モーラ発音アライメント推論エンジンを、外部依存ゼロの純粋 Swift（Swift 6.0 / macOS 14+ / iOS 17+）へ移植したパッケージです。

- **全 7 モデル完全互換**: 本家 `google/mecari` リリースタグ **`models-20261226`** で配布される全 7 種の `.bin` モデルすべてに対応し、Linux 上の本家 C++ 実装と `0 diff` で完全一致する推論結果を提供します。
- **ゼロ依存・ゼロコピー推論**: コアライブラリ `Mecari` はサードパーティ依存やネットワーク処理を一切持たず、ローカルの学習済み `.bin` モデルを `mmap` で直接メモリマップして動作します（`EliasFanoDecoder`、2-way セットアソシアティブ `FeatureLookupCache`、`AccentEdgeWeightCache` 対応）。
- **タグ指定モデル取得ツール同梱**: 同梱 CLI `mecari-cli` および SwiftPM Command Plugin `DownloadMecariModels` により、指定タグの全 7 モデルを GitHub Releases から取得し、`SHA256SUMS.txt` でハッシュ検証できます。

---

## 対応モデル（`models-20261226` 全 7 種）

| モデルファイル | 識別子 | 公開 API | 出力表現・用途 |
| :--- | :--- | :--- | :--- |
| `mecari_prons.bin` | `MJL0` | `MecariAnalyzer` (`.pronunciation`) | 発音表現（`東京` → `とーきょー`、助詞 `は` → `わ`） |
| `mecari_readings.bin` | `MJL0` | `MecariAnalyzer` (`.reading`) | ふりがな読み表現（`東京` → `とうきょう`、助詞 `は` → `は`） |
| `mecari_tenji.bin` | `MJL0` | `MecariAnalyzer` (`.tenji`) | 点字用読み表現（`東京` → `とーきょー`、`平成` → `へいせい`、助詞 `は` → `わ`） |
| `mecari_prons_pitch.bin` | `MJLL` | `MecariAnalyzer` (`hasPitchAccent() == true`) | 発音表現 ＋ サブワード単位の東京式ピッチアクセント予測（アクセント句境界 `^`・核位置 `!`） |
| `mecari_readings_pitch.bin` | `MJLL` | `MecariAnalyzer` (`hasPitchAccent() == true`) | ふりがな読み表現 ＋ サブワード単位の東京式ピッチアクセント予測 |
| `mecari_foreign_to_kana.bin` | `FTK0` | `ForeignToKanaModel` | 外来語単体→ひらがな変換（G2P 構造化パーセプトロン ＋ 制約付き A* 探索） |
| `mecari_pron_aligner.bin` | `PronAlignerDataFbs` | `PronAlignerModel` / `PronConverter` | 文字×モーラ発音アライメント、読み→発音／点字読み変換、助詞 `は→わ` 補正、ふりがな自明スパン分割 |

---

## インストール（Swift Package Manager）

`Mecari.swift` は同一リリースコミットに対して **SemVer タグ**（`YYYY.MMDD.PATCH`）と **本家モデル同名タグ**（`models-YYYYMMDD`）の両方を付与します。

| `Mecari.swift` SemVer タグ | 対応する本家 `google/mecari` タグ |
| :--- | :--- |
| `2026.1226.0` | `models-20261226` |

`Package.swift` に以下を追加します：

```swift
dependencies: [
    // SemVer で追従する場合（同一モデルタグに対する Swift 側の修正パッチを受け取る）
    .package(url: "https://github.com/octu0/Mecari.swift.git", from: "2026.1226.0"),
    // または本家モデルタグ名で厳密に固定する場合
    // .package(url: "https://github.com/octu0/Mecari.swift.git", exact: "models-20261226"),
]
```

ターゲットの依存関係に `"Mecari"` を追加します：

```swift
.target(
    name: "YourApp",
    dependencies: [
        .product(name: "Mecari", package: "Mecari.swift")
    ]
)
```

---

## 学習済みモデルのダウンロード

モデルの重みファイルは [google/mecari Releases](https://github.com/google/mecari/releases) で配布されています。既定で `models-20261226` の全 7 モデルを取得し、`SHA256SUMS.txt` で検証します。

### 1. SwiftPM Command Plugin を使う場合（利用者プロジェクトから実行）

```bash
swift package \
  --allow-network-connections all \
  --allow-writing-to-package-directory \
  download-mecari-models \
  --tag models-20261226 \
  --output Models
```

特定のモデルのみ取得する場合は `--model`（`prons`, `readings`, `tenji`, `prons_pitch`, `readings_pitch`, `foreign_to_kana`, `pron_aligner` を複数指定可）を渡します：

```bash
swift package \
  --allow-network-connections all \
  --allow-writing-to-package-directory \
  download-mecari-models \
  --tag models-20261226 \
  --model prons_pitch \
  --model pron_aligner \
  --output Models
```

### 2. `mecari-cli` を直接使う場合

```bash
# 全 7 モデルを取得・SHA-256 検証
swift run mecari-cli download --tag models-20261226 --output Models
```

---

## Swift API の使い方

### 1. 発音・読み・点字読み・ピッチアクセント予測（`MecariAnalyzer`）

`MJL0`（アクセントなし）と `MJLL`（ピッチアクセント付き）の両方を同一の `MecariAnalyzer` でロードできます。URL・分数・比率・基数接頭辞（`0b`/`0o`/`0x`）・時刻＋タイムゾーン・日付＋元号＋年リスト・通貨・助数詞音便など本家の全 Semiotics に対応しています。

```swift
import Mecari

let analyzer = try MecariAnalyzer(modelPath: "Models/mecari_prons_pitch.bin")
// analyzer.outputType() -> .pronunciation
// analyzer.hasPitchAccent() -> true

let tokens = analyzer.analyze("今日は天気がいいですか？")
for token in tokens {
    for subword in token.subwords {
        if let accent = subword.pitchAccent {
            print("\(token.surface): \(subword.pronunciation) (start=\(accent.phraseStart), drop=\(accent.downPitchMora))")
        }
    }
}
```

### 2. 外来語単体のかな変換（`ForeignToKanaModel`）

```swift
import Mecari

let ftk = try ForeignToKanaModel(modelPath: "Models/mecari_foreign_to_kana.bin")
if let readings = ftk.transliterate("antigravity") {
    print(readings.joined(separator: " "))
}
```

### 3. 文字×モーラ発音アライメントと読み・ふりがな変換（`PronAlignerModel` / `PronConverter` / `FuzzyPronMatch`）

```swift
import Mecari

let aligner = try PronAlignerModel(modelPath: "Models/mecari_pron_aligner.bin")

// 文字×モーラ単位のアライメント（未知漢字を含む場合は alignRobust も利用可能）
let aligned = aligner.align(surface: "東京大学", pronunciation: "とうきょうだいがく")
// aligned.slicePronunciation(characterBegin: 0, characterEnd: 2) -> "とうきょう"

// 境界誤長音化を防ぎつつ読みから標準発音／点字読みへ変換（武井: たけー -> たけい、女王: じょおう -> じょおー）
let ttsPron = PronConverter.toPronunciation(surface: "武井", reading: "たけー", aligner: aligner)
let tenjiPron = PronConverter.toTenjiReading(surface: "平成", reading: "へいせい", aligner: aligner)

// ふりがな（ルビ）用の自明かな／非自明漢字スパン分割
let spans = PronConverter.alignFuriganaSpans(
    surface: "この話は可笑しい",
    pronunciation: "このはなしわおかしー",
    aligner: aligner
)

// 読み・発音の音韻的等価判定
let matched = FuzzyPronMatch.isEquivalent("おうさま", "おーさま")
```

---

## CLI の使い方（`mecari-cli`）

```bash
# 解析（format: reading | katakana | mcorpus | ltsv | tsv）
swift run mecari-cli analyze --model Models/mecari_prons_pitch.bin --format mcorpus "今日は天気がいいですか？"
swift run mecari-cli analyze --model Models/mecari_readings_pitch.bin --format ltsv "今日は天気がいいですか？"

# 外来語かな変換
swift run mecari-cli transliterate --model Models/mecari_foreign_to_kana.bin "world"

# 文字×モーラ発音アライメント（--robust で未知漢字補間有効）
swift run mecari-cli align-pron --model Models/mecari_pron_aligner.bin $'東京\tとうきょう'

# 読み→発音／点字読み／助詞は→わ／ふりがなスパン変換（mode: tts | tenji | ha-to-wa | furigana）
swift run mecari-cli convert-pron --model Models/mecari_pron_aligner.bin --mode tts $'武井\tたけー'
swift run mecari-cli convert-pron --model Models/mecari_pron_aligner.bin --mode furigana $'この話は可笑しい\tこのはなしわおかしー'
```

---

## ライセンス

Apache License 2.0（本家 [google/mecari](https://github.com/google/mecari) と同一ライセンスです。[LICENSE](LICENSE) を参照してください）。
