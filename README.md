# Mecari.swift

[google/mecari](https://github.com/google/mecari) の日本語発音・読み・点字読み予測推論エンジンを、外部依存ゼロの純粋 Swift（Swift 6.0 / macOS 14+ / iOS 17+）へ移植したパッケージです。

- **ゼロ依存・ゼロコピー推論**: コアライブラリ `Mecari` はサードパーティ依存やネットワーク処理を一切持たず、ローカルの学習済み `.bin` モデルを `mmap` で直接メモリマップして動作します（`EliasFanoDecoder` および 2-way セットアソシアティブ `FeatureLookupCache` 対応）。
- **本家リリースタグ追従**: 本家 `google/mecari` のモデルリリースタグ（現在 **`models-20261226`**）と同一の推論仕様に追従し、SemVer タグと本家同名タグの双方を提供します。
- **タグ指定モデル取得ツール同梱**: 同梱 CLI `mecari-cli` および SwiftPM Command Plugin `DownloadMecariModels` により、任意のタグの学習済みモデルを GitHub Releases から取得し、`SHA256SUMS.txt` でハッシュ検証できます。

---

## 対応モデル（`models-20261226`）

| モデルファイル | 識別子 | 公開 API | 出力表現 |
| :--- | :--- | :--- | :--- |
| `mecari_prons.bin` | `MJL0` | `MecariAnalyzer` (`.pronunciation`) | 発音表現（`東京` → `とーきょー`、助詞 `は` → `わ`） |
| `mecari_readings.bin` | `MJL0` | `MecariAnalyzer` (`.reading`) | ふりがな読み表現（`東京` → `とうきょう`、助詞 `は` → `は`） |
| `mecari_tenji.bin` | `MJL0` | `MecariAnalyzer` (`.tenji`) | 点字用読み表現（`東京` → `とーきょー`、`平成` → `へいせい`、助詞 `は` → `わ`） |
| `mecari_foreign_to_kana.bin` | `FTK0` | `ForeignToKanaModel` | 外来語単体→ひらがな変換 |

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

モデルの重みファイルは [google/mecari Releases](https://github.com/google/mecari/releases) で配布されています。利用側のプロジェクトまたは本リポジトリから、リリースタグを指定して取得・SHA-256 検証できます。

### 1. SwiftPM Command Plugin を使う場合（利用者プロジェクトから実行）

```bash
swift package \
  --allow-network-connections all \
  --allow-writing-to-package-directory \
  download-mecari-models \
  --tag models-20261226 \
  --output Models
```

特定のモデルのみ取得する場合は `--model`（複数指定可）を渡します：

```bash
swift package \
  --allow-network-connections all \
  --allow-writing-to-package-directory \
  download-mecari-models \
  --tag models-20261226 \
  --model prons \
  --model readings \
  --output Models
```

### 2. `mecari-cli` を直接使う場合

```bash
# Phase 1 対応の 4 モデル（prons / readings / tenji / foreign_to_kana）を取得
swift run mecari-cli download --tag models-20261226 --output Models

# リリースに含まれる全モデルを取得する場合
swift run mecari-cli download --tag models-20261226 --all --output Models
```

---

## Swift API の使い方

### 日本語の発音・読み・点字読み予測（`MecariAnalyzer`）

```swift
import Mecari

let analyzer = try MecariAnalyzer(modelPath: "Models/mecari_prons.bin")
// analyzer.outputType() -> .pronunciation (.reading / .tenji も同一 API で自動判別)

let tokens = analyzer.analyze("私は東京へ行く")
for token in tokens {
    print("\(token.surface)\t\(token.reading())")
}
// 私      わたし
// は      わ
// 東京    とーきょー
// へ      え
// 行く    いく

let hiragana = tokens.map { $0.reading() }.joined()
let katakana = JapaneseUtil.toKatakana(hiragana)
// hiragana: "わたしわとーきょーえいく"
// katakana: "ワタシワトーキョーエイク"
```

### 外来語単体のかな変換（`ForeignToKanaModel`）

```swift
import Mecari

let ftk = try ForeignToKanaModel(modelPath: "Models/mecari_foreign_to_kana.bin")
if let readings = ftk.transliterate("mecari") {
    print(readings.joined(separator: " "))
}
```

---

## CLI の使い方（`mecari-cli`）

```bash
# 読み予測（format: reading | katakana | mcorpus | tsv）
swift run mecari-cli analyze --model Models/mecari_prons.bin --format mcorpus "私は東京へ行く"

# 点字用読み予測
swift run mecari-cli analyze --model Models/mecari_tenji.bin --format reading "平成10年"

# 外来語かな変換
swift run mecari-cli transliterate --model Models/mecari_foreign_to_kana.bin "mecari"
```

---

## ライセンス

Apache License 2.0（本家 [google/mecari](https://github.com/google/mecari) と同一ライセンスです。[LICENSE](LICENSE) を参照してください）。
