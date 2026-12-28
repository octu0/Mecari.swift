# Mecari.swift

A Swift port of the [google/mecari](https://github.com/google/mecari) inference engine for Japanese pronunciation, reading, Tenji braille reading, pitch accent, foreign-to-kana transliteration, and character-to-mora pronunciation alignment.

- **Model compatibility**: Supports the 7 `.bin` models distributed by `google/mecari` (`MJL0`, `MJLL`, `FTK0`, and `PronAlignerDataFbs`), matching the upstream release tag implementation.
- **Memory-mapped inference**: The `Mecari` library has no external package dependencies or network operations, reading local `.bin` files via `mmap` (`EliasFanoDecoder`, two-way set-associative `FeatureLookupCache`, and `AccentEdgeWeightCache`).
- **Model download tooling**: Includes `MecariCLI` and the `DownloadMecariModels` SwiftPM command plugin to download model files from GitHub Releases and verify checksums against `SHA256SUMS.txt`.

---

## Supported Models

| Model File | Identifier | Public API | Output & Purpose |
| :--- | :--- | :--- | :--- |
| `mecari_prons.bin` | `MJL0` | `MecariAnalyzer` (`.pronunciation`) | Spoken pronunciation (`東京` → `とーきょー`, particle `は` → `わ`) |
| `mecari_readings.bin` | `MJL0` | `MecariAnalyzer` (`.reading`) | Furigana reading (`東京` → `とうきょう`, particle `は` → `は`) |
| `mecari_tenji.bin` | `MJL0` | `MecariAnalyzer` (`.tenji`) | Tenji braille reading (`東京` → `とーきょー`, `平成` → `へいせい`, particle `は` → `わ`) |
| `mecari_prons_pitch.bin` | `MJLL` | `MecariAnalyzer` (`hasPitchAccent() == true`) | Spoken pronunciation with subword Tokyo-type pitch accent (`^` phrase start, `!` downstep) |
| `mecari_readings_pitch.bin` | `MJLL` | `MecariAnalyzer` (`hasPitchAccent() == true`) | Furigana reading with subword Tokyo-type pitch accent |
| `mecari_foreign_to_kana.bin` | `FTK0` | `ForeignToKanaModel` | Standalone foreign-word-to-Hiragana transliteration (G2P structured perceptron with constrained A* search) |
| `mecari_pron_aligner.bin` | `PronAlignerDataFbs` | `PronAlignerModel` / `PronConverter` | Character-to-mora pronunciation alignment, reading-to-pronunciation / Tenji conversion, particle `は→わ` rewriting, and furigana span segmentation |

---

## Installation

Add `Mecari.swift` to your `Package.swift` dependencies:

```swift
dependencies: [
    .package(url: "https://github.com/octu0/Mecari.swift.git", from: "2026.1226.1")
]
```

Then add `Mecari` to your target dependencies:

```swift
.target(
    name: "YourApp",
    dependencies: [
        .product(name: "Mecari", package: "Mecari.swift")
    ]
)
```

---

## Downloading Pretrained Models

Pretrained model weights are distributed on [google/mecari Releases](https://github.com/google/mecari/releases). The SwiftPM plugin and `MecariCLI` verify downloaded files against `SHA256SUMS.txt`.

### 1. SwiftPM Command Plugin

```bash
swift package \
  --allow-network-connections all:443 \
  --allow-writing-to-package-directory \
  download-mecari-models \
  --output Models
```

To download specific models, pass `--model` (`prons`, `readings`, `tenji`, `prons_pitch`, `readings_pitch`, `foreign_to_kana`, `pron_aligner`):

```bash
swift package \
  --allow-network-connections all:443 \
  --allow-writing-to-package-directory \
  download-mecari-models \
  --model prons_pitch \
  --model pron_aligner \
  --output Models
```

### 2. `MecariCLI`

```bash
swift run MecariCLI download --output Models
```

---

## Usage

### 1. Pronunciation, Reading, Tenji, and Pitch Accent (`MecariAnalyzer`)

`MecariAnalyzer` loads `MJL0` (pronunciation, reading, Tenji) and `MJLL` (with pitch accent) models, including semiotic verbalization for numbers, currencies, counter-suffix euphony, fractions, ratios, base-prefixed digits (`0b`/`0o`/`0x`), clock times with time zones, calendar and regnal dates, and URLs.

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

### 2. Foreign-to-Kana Transliteration (`ForeignToKanaModel`)

```swift
import Mecari

let ftk = try ForeignToKanaModel(modelPath: "Models/mecari_foreign_to_kana.bin")
if let readings = ftk.transliterate("antigravity") {
    print(readings.joined(separator: " "))
}
```

### 3. Pronunciation Alignment and Conversion (`PronAlignerModel` / `PronConverter` / `FuzzyPronMatch`)

```swift
import Mecari

let aligner = try PronAlignerModel(modelPath: "Models/mecari_pron_aligner.bin")

// Character-to-mora alignment (use alignRobust when input may contain unknown kanji)
let aligned = aligner.align(surface: "東京大学", pronunciation: "とうきょうだいがく")
// aligned.slicePronunciation(characterBegin: 0, characterEnd: 2) -> "とうきょう"

// Convert reading to spoken pronunciation or Tenji reading while respecting kanji boundaries
let ttsPron = PronConverter.toPronunciation(surface: "武井", reading: "たけー", aligner: aligner)
let tenjiPron = PronConverter.toTenjiReading(surface: "平成", reading: "へいせい", aligner: aligner)

// Split mixed kanji/kana text into trivial kana spans and ruby-annotated kanji spans
let spans = PronConverter.alignFuriganaSpans(
    surface: "この話は可笑しい",
    pronunciation: "このはなしわおかしー",
    aligner: aligner
)

// Phonological equivalence check across long-vowel and kana variations
let matched = FuzzyPronMatch.isEquivalent("おうさま", "おーさま")
```

---

## Mecari.swift Extensions

### Lattice Reading Candidates (`MecariAnalyzer.analyzeCandidates`)

Upstream `mecari` returns a single Viterbi best path per input. In Japanese, expressions such as `抱いて` share the same kanji surface across distinct readings (`だいて` and `いだいて`) whose relative ranking may not change from surrounding text alone.

`Mecari.swift` adds `MecariAnalyzer.analyzeCandidates(_:maxCount:)`, which traverses the scored lattice and returns up to `maxCount` distinct Hiragana readings paired with their path scores (`MecariCandidate`) in descending score order. Paths that produce the same Hiragana reading under different token segmentations are merged under the highest-scoring path.

```swift
import Mecari

let analyzer = try MecariAnalyzer(modelPath: "Models/mecari_readings.bin")
let candidates = analyzer.analyzeCandidates("抱いて", maxCount: 5)
for candidate in candidates {
    print("\(candidate.reading)\t\(candidate.score)")
}
// だいて	-10.707592
// いだいて	-10.770433
// かかえいて	-12.939013
```

---

## CLI Usage (`MecariCLI`)

```bash
# Analyze text (format: reading | katakana | mcorpus | ltsv | tsv)
swift run MecariCLI analyze --model Models/mecari_prons_pitch.bin --format mcorpus "今日は天気がいいですか？"
swift run MecariCLI analyze --model Models/mecari_readings_pitch.bin --format ltsv "今日は天気がいいですか？"

# List ranked reading candidates and path scores (Mecari.swift extension)
swift run MecariCLI candidates --model Models/mecari_readings.bin --max-count 5 "抱いて"

# Transliterate foreign words to Hiragana
swift run MecariCLI transliterate --model Models/mecari_foreign_to_kana.bin "world"

# Align characters and moras (pass --robust to allow unknown kanji spans)
swift run MecariCLI align-pron --model Models/mecari_pron_aligner.bin $'東京\tとうきょう'

# Convert readings (mode: tts | tenji | ha-to-wa | furigana)
swift run MecariCLI convert-pron --model Models/mecari_pron_aligner.bin --mode tts $'武井\tたけー'
swift run MecariCLI convert-pron --model Models/mecari_pron_aligner.bin --mode furigana $'この話は可笑しい\tこのはなしわおかしー'
```

---

## License

Apache License 2.0. See [LICENSE](LICENSE) for details.
