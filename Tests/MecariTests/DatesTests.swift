import Testing
@testable import Mecari

@Suite
struct DatesTests {
    private static func populateDateNodes(
        _ input: String,
        outputType: MecariOutputType
    ) throws -> [(type: SemioticType, surface: String, pron: String)] {
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([("x", [[PronPart.plain("えっくす")]])])
        let lexicon = try lexBytes.withUnsafeBytes { raw in
            try Lexicon(table: FlatTable.root(of: raw))
        }
        var pop = Populator(
            lattice: Lattice(MecariText(input)),
            outputType: outputType,
            lexicon: lexicon,
            suffixWords: nil,
            money: nil,
            timeZoneData: nil,
            foreignToKana: nil
        )
        pop.populateAfterDictionary()
        return pop.lattice.nodes
            .enumerated()
            .compactMap { nodeId, node in
                guard let sType = SemioticType(rawValue: node.semioticType) else {
                    return nil
                }
                switch sType {
                case .dateDM, .dateMD, .dateMY, .dateYM, .dateYMD, .dateDMY, .dateMDY, .dateRYMD, .yearsList:
                    return (
                        type: sType,
                        surface: pop.lattice.surface(of: nodeId),
                        pron: node.parts.map(\.pron).joined(separator: " ")
                    )
                default:
                    return nil
                }
            }
    }

    // Verifies 2-part and 3-part dates, regnal-era dates (`R6-4-1`, `令和6.4.14`), special calendar days (`ついたち`, `じゅーよっか`, `はつか`), `4年 -> よねん`, and `YEARS_LIST`.
    @Test
    func populatesCalendarRegnalDatesAndYearLists() throws {
        let ymd = try Self.populateDateNodes("2024/04/01", outputType: .pronunciation)
        let ymdMatch = ymd.first { $0.type == .dateYMD }
        #expect(ymdMatch?.pron == "にせん に じゅー よ ねん し がつ ついたち")

        let regnal = try Self.populateDateNodes("R6-4-14", outputType: .pronunciation)
        let rymdMatch = regnal.first { $0.type == .dateRYMD }
        #expect(rymdMatch?.surface == "R6-4-14")
        #expect(rymdMatch?.pron == "れーわ ろく ねん し がつ じゅー よっ か")

        let regnalReading = try Self.populateDateNodes("平4.9.20", outputType: .reading)
        let heiseiMatch = regnalReading.first { $0.type == .dateRYMD }
        #expect(heiseiMatch?.surface == "平4.9.20")
        #expect(heiseiMatch?.pron == "へいせい よ ねん く がつ はつか")

        let singleDigitMD = try Self.populateDateNodes("7/8", outputType: .reading)
        #expect(singleDigitMD.count == 1)
        #expect(singleDigitMD[0].type == .dateMD)
        #expect(singleDigitMD[0].pron == "しち がつ よう か")

        let yearsList = try Self.populateDateNodes("1966、1970、2004", outputType: .pronunciation)
        let yearsMatch = yearsList.first { $0.type == .yearsList }
        #expect(yearsMatch?.pron == "せん きゅーひゃく ろく じゅー ろく sil-s せん きゅーひゃく なな じゅー sil-s にせん よん")
    }
}
