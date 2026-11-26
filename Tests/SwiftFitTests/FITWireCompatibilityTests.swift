import Foundation
import Testing

@testable import SwiftFit

@Suite struct FITWireCompatibilityTests {
  // Two local definitions. Record 0 supplies a full timestamp; record 1
  // supplies only a big-endian speed. Its header rolls the low five bits over.
  private static let compressed: [UInt8] = [
    0x40, 0, 0, 20, 0, 1, 253, 4, 0x86,
    0, 31, 0, 0, 0,
    0x41, 0, 1, 0, 20, 1, 6, 2, 0x84,
    0xA1, 0x13, 0x88,
  ]

  private func file(_ data: [UInt8], headerSize: UInt8 = 12) -> [UInt8] {
    var bytes: [UInt8] = [headerSize, 0x10, 0, 0, UInt8(data.count), 0, 0, 0, 46, 70, 73, 84]
    if headerSize == 14 { bytes += [0, 0] }
    bytes += data
    let crc = FITCRC.compute(bytes)
    return bytes + [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
  }

  @Test(arguments: [UInt8(12), 14])
  func referenceLayoutAndOptionalHeaderCRC(headerSize: UInt8) throws {
    let fit = try FITFile(
      bytes: file(Self.compressed, headerSize: headerSize),
      options: .init(validateFileCRC: true, validateHeaderCRC: true))
    #expect(fit.headerCRCValid == nil)
    #expect(fit.messages.map { $0.uint32Field(number: 253) } == [31, 33])
    #expect(fit.messages.last?.uint16Field(number: 6) == 5000)
  }

  @Test func legacySwiftFitLayout() throws {
    let payload: [UInt8] = [
      0x40, 0, 0, 20, 0, 2, 3, 1, 2, 253, 4, 0x86,
      0, 120, 31, 0, 0, 0, 0x81, 121,
    ]
    let fit = try FITFile(bytes: file(payload), options: .init(useLegacySwiftFitCompressedLayout: true))
    #expect(fit.messages.map { $0.uint32Field(number: 253) } == [31, 33])
    #expect(fit.messages.last?.uint8Field(number: 3) == 121)
  }

  @Test func chainResetsDefinitionsAndValidatesEachCRC() throws {
    let one = file(Self.compressed)
    let two = file(Self.compressed, headerSize: 14)
    let strict = FITDecodeOptions(validateFileCRC: true, validateHeaderCRC: true)
    #expect(throws: FITError.trailingData) { try FITFile(bytes: one + two) }
    #expect(try FITFile.decodeChain(bytes: one + two, options: strict).map { $0.messages.count } == [2, 2])
    #expect(throws: FITError.invalidRecordHeader(0)) { try FITFile.decodeChain(bytes: one + file([0])) }
    var damaged = two
    damaged[damaged.count - 1] ^= 1
    #expect(throws: FITError.self) { try FITFile.decodeChain(bytes: one + damaged, options: strict) }
  }

  @Test func payloadBoundaryIsIndependentOfCRC() throws {
    #expect(throws: FITError.truncated) { try FITFile(bytes: file(Array(Self.compressed.dropLast()))) }
    #expect(throws: FITError.truncated) { try FITFile(bytes: file([0x40, 0, 0, 1, 0, 1, 3, 1])) }
  }

  @Test func writerCanRedefineHandlesUsedByCompressedRecords() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let local = try writer.define(globalMessageNumber: 20, fields: [(253, 4, .uint32), (3, 1, .uint8)])
    for timestamp: UInt32 in [0, 1, 50, 51, 52, 2] {
      try writer.write(localType: local, values: [.uint32(timestamp), .uint8(100)])
    }
    try writer.define(globalMessageNumber: 18, localType: local, fields: [(253, 4, .uint32), (5, 1, .enumType)])
    try writer.write(localType: local, values: [.uint32(3), .enumType(2)])
    let fit = try FITFile(bytes: writer.finish())
    #expect(fit.messages.compactMap { $0.uint32Field(number: 253) } == [0, 1, 50, 51, 52, 2, 3])
    #expect(fit.messages.last?.globalMessageNumber == 18)
    #expect(fit.messages.last?.enumField(number: 5) == 2)
  }

  @Test func reusesCompressedDefinitionAcrossTimestampGaps() throws {
    let timestamps: [UInt32] = (0..<16).flatMap { group in
      let start = UInt32(group) * 60
      return [start, start + 1]
    }

    func encode(compressed: Bool) throws -> [UInt8] {
      var writer = FITWriter()
      writer.useCompressedTimestamps = compressed
      let local = try writer.define(
        globalMessageNumber: 20, fields: [(253, 4, .uint32), (3, 1, .uint8)],
        developerFields: [(0, 2, 0, .byte)])
      for (index, time) in timestamps.enumerated() {
        try writer.write(localType: local, values: [.uint32(time), .uint8(100), .bytes([5, UInt8(index)])])
      }
      return try writer.finish()
    }

    let compressed = try encode(compressed: true)
    let full = try encode(compressed: false)
    #expect(compressed.count < full.count)
    let fit = try FITFile(bytes: compressed, options: .init(validateFileCRC: true))
    #expect(fit.messages.map { $0.uint32Field(number: 253) } == timestamps)
    #expect(fit.messages.map { $0.uint8Field(number: 3) } == Array(repeating: 100, count: timestamps.count))
    #expect(
      fit.messages.map { $0.developerField(number: 0, developerDataIndex: 0)?.values }
        == timestamps.indices.map { [.byte(5), .byte(UInt8($0))] })
  }

  @Test func normalDefinitionsCanClaimAllCompressedTimestampSlots() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let local = try writer.define(globalMessageNumber: 20, fields: [(253, 4, .uint32), (3, 1, .uint8)])
    try writer.write(localType: local, values: [.uint32(30), .uint8(100)])
    try writer.write(localType: local, values: [.uint32(31), .uint8(101)])

    for number in UInt8(1)...3 {
      let other = try writer.define(globalMessageNumber: UInt16(number), fields: [(0, 1, .uint8)])
      #expect(other == number)
      try writer.write(localType: other, values: [.uint8(number)])
    }
    try writer.write(localType: local, values: [.uint32(32), .uint8(102)])

    let fit = try FITFile(bytes: writer.finish())
    #expect(fit.messages.map(\.globalMessageNumber) == [20, 20, 1, 2, 3, 20])
    #expect(fit.messages.compactMap { $0.uint32Field(number: 253) } == [30, 31, 32])
    #expect(fit.messages.compactMap { $0.uint8Field(number: 3) } == [100, 101, 102])
  }

  @Test(arguments: [BaseType.sint64, .uint64, .uint64z])
  func versionOneRejectsVersionTwoIntegerTypes(type: BaseType) {
    var writer = FITWriter(protocolVersion: .v1)
    #expect(throws: FITWriterError.requiresProtocol2) {
      try writer.define(globalMessageNumber: 20, fields: [(0, 8, type)])
    }
  }

  @Test func resolvesDeveloperTypeAtTheDataMessage() throws {
    var writer = FITWriter()
    let record = try writer.define(globalMessageNumber: 20, developerFields: [(1, 4, 2, .float32)])
    let description = try writer.define(
      globalMessageNumber: 206, fields: [(0, 1, .uint8), (1, 1, .uint8), (2, 1, .uint8)])
    try writer.write(localType: description, values: [.uint8(2), .uint8(1), .uint8(0x88)])
    try writer.write(localType: record, values: [.float32(12.5)])
    let fit = try FITFile(bytes: writer.finish())
    #expect(fit.messages.last?.developerField(number: 1, developerDataIndex: 2)?.values == [.float32(12.5)])
  }

  @Test func developerFieldNumbersAreScopedToTheirOwner() throws {
    var writer = FITWriter()
    let local = try writer.define(
      globalMessageNumber: 20, fields: [(253, 4, .uint32)],
      developerFields: [(3, 1, 0, .byte), (3, 1, 1, .byte)])
    try writer.write(localType: local, values: [.uint32(23), .byte(17), .byte(42)])
    let record = try #require(FITFile(bytes: writer.finish()).messages.first)
    #expect(record.uint8Field(number: 3) == nil)
    #expect(record.developerField(number: 3, developerDataIndex: 0)?.values == [.byte(17)])
    #expect(record.developerField(number: 3, developerDataIndex: 1)?.values == [.byte(42)])
  }

  @Test func decodesSubspansAndKeepsMisSizedFieldsInWireOrder() throws {
    let payload: [UInt8] = [
      0x40, 0, 1, 0, 21, 3, 3, 1, 0x86, 9, 3, 0x84, 10, 2, 0x84,
      0, 0, 0x12, 0xFF, 0x34, 0xAB, 0xCD,
    ]
    let one = file(payload)
    let framed = Data([99] + one + one + [99])
    let span = framed.span.extracting(1..<(framed.count - 1))
    let files = try FITFile.decodeChain(span: span, options: .init(validateFileCRC: true))
    #expect(files.count == 2)
    let fit = try FITFile(span: span.extracting(first: one.count))
    let event = try #require(fit.messages.first)
    #expect(event.field(number: 3)?.baseType == .uint32)
    #expect(event.uint8Field(number: 3) == 0)
    #expect(event.field(number: 9)?.values == [.byte(0x12), .byte(0xFF), .byte(0x34)])
    #expect(event.uint16Field(number: 10) == 0xABCD)
  }

  @Test func byteFieldsUseAWholeFieldInvalidSentinel() throws {
    var writer = FITWriter()
    let id = try writer.define(
      globalMessageNumber: FITGlobalMessage.developerDataID,
      fields: [(3, 1, .uint8), (0, 16, .byte), (1, 16, .byte)])
    let mixed = [UInt8(0xFF), 0x11] + Array(repeating: UInt8(0xFF), count: 14)
    try writer.write(localType: id, values: [.uint8(0), .invalid, .bytes(mixed)])
    let fit = try FITFile(bytes: writer.finish())
    let message = try #require(fit.messages.first)
    #expect(message.field(number: 0)?.values == [.invalid])
    #expect(message.field(number: 1)?.values == mixed.map(Value.byte))
    let developer = try #require(fit.developerDataIDs[0])
    #expect(developer.developerId == nil)
    #expect(developer.applicationId == mixed)
  }
}
