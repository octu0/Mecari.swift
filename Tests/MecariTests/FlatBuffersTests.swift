import Testing
@testable import Mecari

@Suite
struct FlatBuffersTests {
    @Test
    func readsScalarsVectorsStructsAndNestedTables() {
        var nestedBuilder = TestFlatBufferBuilder()
        let nestedString = nestedBuilder.writeString("inner")
        let nestedRoot = nestedBuilder.writeTable([
            .offset(nestedString),
            .uint16(0x1234)
        ])
        let nestedBytes = nestedBuilder.finish(
            rootTableOffset: nestedRoot,
            identifier: "INR0"
        )

        var builder = TestFlatBufferBuilder()
        let childA = builder.writeTable([.uint32(100)])
        let childB = builder.writeTable([.uint32(200)])
        let childTablesVec = builder.writeOffsetsVector([childA, childB])
        let stringsVec = builder.writeStringsVector(["東京", "大阪"])
        let floatsVec = builder.writeFloatsVector([1.5, -2.25, 0.0])
        let nestedVec = builder.writeBytesVector(nestedBytes, alignment: 4)
        let structPayload: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88]

        let rootOffset = builder.writeTable([
            .uint8(7),
            .none,
            .uint16(513),
            .uint32(0xDEAD_BEEF),
            .inlineStruct(structPayload),
            .offset(childTablesVec),
            .offset(stringsVec),
            .offset(floatsVec),
            .offset(nestedVec)
        ])
        let bufferBytes = builder.finish(
            rootTableOffset: rootOffset,
            identifier: "MJL0"
        )

        bufferBytes.withUnsafeBytes { raw in
            #expect(FlatTable.identifier(of: raw) == "MJL0")
            let root = FlatTable.root(of: raw)

            #expect(root.hasField(0))
            #expect(root.hasField(1) != true)
            #expect(root.uint8(0) == 7)
            #expect(root.uint8(1) == 0)
            #expect(root.uint8OrDefault(1, defaultValue: 42) == 42)
            #expect(root.uint16(2) == 513)
            #expect(root.uint32(3) == 0xDEAD_BEEF)
            #expect(root.uint32OrDefault(99, defaultValue: 999) == 999)

            let structPos = root.structPosition(4)
            #expect(structPos != nil)
            if let pos = structPos {
                #expect(readUInt64LE(raw, at: pos) == 0x8877_6655_4433_2211)
            }

            let children = root.tables(5)
            #expect(children.count == 2)
            #expect(children[0].uint32(0) == 100)
            #expect(children[1].uint32(0) == 200)

            #expect(root.strings(6) == ["東京", "大阪"])
            #expect(root.floats(7) == [1.5, -2.25, 0.0])

            let inner = root.nestedRoot(8)
            #expect(inner != nil)
            if let innerTable = inner {
                #expect(innerTable.string(0) == "inner")
                #expect(innerTable.uint16(1) == 0x1234)
            }
        }
    }
}
