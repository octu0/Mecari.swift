import Testing
@testable import Mecari

@Suite
struct UnicodeDataTests {
    // Guards the numeric range tables against accidental reordering, truncation, or out-of-range script indices.
    @Test
    func rangeTablesAreStrictlyMonotonicAndValid() {
        let starts = UnicodeData.rangeStarts
        let values = UnicodeData.rangePackedValues
        let scriptCount = UnicodeData.scriptNames.count

        #expect(starts.count == 4652)
        #expect(starts.count == values.count)
        #expect(starts[0] == 0)

        for index in 1..<starts.count {
            #expect(starts[index - 1] < starts[index])
        }

        for packed in values {
            let scriptIndex = Int(packed & 0xFF)
            #expect(0 <= scriptIndex && scriptIndex < scriptCount)
        }
    }
}
