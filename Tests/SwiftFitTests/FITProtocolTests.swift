import Foundation
import Testing

@testable import SwiftFit

@Suite struct FITProtocolTests {
  @Test func decodesCompressedTimestampRecords() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let recordLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.record,
      fields: [
        (FITField.timestamp, 4, .uint32),
        (0, 1, .uint8),
      ])

    let baseTimestamp: UInt32 = 1_000_000
    try writer.write(
      localType: recordLocal,
      values: [.uint32(baseTimestamp), .uint8(10)])
    try writer.write(
      localType: recordLocal,
      values: [.uint32(baseTimestamp &+ 3), .uint8(11)])
    try writer.write(
      localType: recordLocal,
      values: [.uint32(baseTimestamp &+ 7), .uint8(12)])

    let fit = try FITFile(data: writer.finishData())
    #expect(fit.messages.count == 3)
    #expect(fit.messages[0].uint32Field(number: FITField.timestamp) == baseTimestamp)
    #expect(fit.messages[1].uint32Field(number: FITField.timestamp) == baseTimestamp &+ 3)
    #expect(fit.messages[2].uint32Field(number: FITField.timestamp) == baseTimestamp &+ 7)
  }

  @Test func writerUsesSeparateLocalTypeForCompressedTimestamps() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let recordLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.record,
      fields: [
        (FITField.timestamp, 4, .uint32),
        (0, 1, .uint8),
      ])

    let baseTimestamp: UInt32 = 1_000_000
    try writer.write(localType: recordLocal, values: [.uint32(baseTimestamp), .uint8(10)])
    try writer.write(localType: recordLocal, values: [.uint32(baseTimestamp + 1), .uint8(11)])

    let bytes = try writer.finish()
    // The 14-byte file header, 12-byte full definition, and 6-byte normal record
    // precede the definition for compressed records.
    try #require(bytes.indices.contains(41))
    let compressedLocal = (bytes[41] >> 5) & 0x03
    #expect(compressedLocal != recordLocal)
    #expect(bytes[32] == 0x40 | compressedLocal)
    #expect(bytes[37] == 1)
    #expect(bytes[41] & 0x80 != 0)
    let fit = try FITFile(bytes: bytes)
    #expect(fit.messages.count == 2)
    #expect(fit.messages[1].uint32Field(number: FITField.timestamp) == baseTimestamp + 1)
    #expect(fit.messages[1].uint8Field(number: 0) == 11)
  }

  @Test func writerCompressesWhenTimestampIsLast() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let recordLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.record,
      fields: [
        (0, 1, .uint8),
        (FITField.timestamp, 4, .uint32),
      ])

    let baseTimestamp: UInt32 = 1_000_000
    try writer.write(localType: recordLocal, values: [.uint8(10), .uint32(baseTimestamp)])
    try writer.write(localType: recordLocal, values: [.uint8(11), .uint32(baseTimestamp + 1)])

    let fit = try FITFile(bytes: writer.finish())
    #expect(fit.messages.count == 2)
    #expect(fit.messages[1].uint32Field(number: FITField.timestamp) == baseTimestamp + 1)
    #expect(fit.messages[1].uint8Field(number: 0) == 11)
  }

  @Test func compressedTimestampRollsOverFiveBitBoundary() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let recordLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.record,
      fields: [
        (0, 1, .uint8),
        (FITField.timestamp, 4, .uint32),
      ])

    let beforeRollover: UInt32 = 1_000_031
    try writer.write(localType: recordLocal, values: [.uint8(10), .uint32(beforeRollover)])
    try writer.write(localType: recordLocal, values: [.uint8(11), .uint32(beforeRollover + 1)])
    try writer.write(localType: recordLocal, values: [.uint8(12), .uint32(beforeRollover + 31)])

    let fit = try FITFile(bytes: writer.finish())
    #expect(fit.messages.map { $0.uint32Field(number: FITField.timestamp) } == [
      beforeRollover, beforeRollover + 1, beforeRollover + 31,
    ])
  }

  @Test func writerUsesNormalHeaderForThirtyTwoSecondDelta() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let recordLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.record,
      fields: [(0, 1, .uint8), (FITField.timestamp, 4, .uint32)])

    let timestamp: UInt32 = 1_000_000
    try writer.write(localType: recordLocal, values: [.uint8(1), .uint32(timestamp)])
    try writer.write(localType: recordLocal, values: [.uint8(2), .uint32(timestamp + 32)])

    let bytes = try writer.finish()
    #expect(bytes[32] == recordLocal)
    let fit = try FITFile(bytes: bytes)
    #expect(fit.messages[1].uint32Field(number: FITField.timestamp) == timestamp + 32)
  }

  @Test func writerUsesNormalHeaderForOutOfOrderTimestamp() throws {
    var writer = FITWriter()
    writer.useCompressedTimestamps = true
    let recordLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.record,
      fields: [(0, 1, .uint8), (FITField.timestamp, 4, .uint32)])

    let timestamp: UInt32 = 1_000_000
    try writer.write(localType: recordLocal, values: [.uint8(1), .uint32(timestamp)])
    try writer.write(localType: recordLocal, values: [.uint8(2), .uint32(timestamp - 1)])

    let bytes = try writer.finish()
    #expect(bytes[32] == recordLocal)
    let fit = try FITFile(bytes: bytes)
    #expect(fit.messages[1].uint32Field(number: FITField.timestamp) == timestamp - 1)
  }

  @Test func writerRejectsUnknownLocalType() throws {
    var writer = FITWriter()
    #expect(throws: FITWriterError.unknownLocalType(9)) {
      try writer.write(localType: 9, values: [.uint8(1)])
    }
  }

  @Test func writerRejectsValueWithWrongBaseType() throws {
    var writer = FITWriter()
    let local = try writer.define(
      globalMessageNumber: 0,
      fields: [(7, 4, .uint32)])
    #expect(throws: FITWriterError.valueTypeMismatch(fieldNumber: 7, expected: .uint32)) {
      try writer.write(localType: local, values: [.uint8(1)])
    }
  }

  @Test func writerRejectsScalarWithWrongEncodedSize() throws {
    var writer = FITWriter()
    let local = try writer.define(
      globalMessageNumber: 0,
      fields: [(7, 8, .uint32)])
    #expect(throws: FITWriterError.valueSizeMismatch(
      fieldNumber: 7, expected: 8, actual: 4
    )) {
      try writer.write(localType: local, values: [.uint32(1)])
    }
  }

  @Test func writerRejectsOversizedString() throws {
    var writer = FITWriter()
    let local = try writer.define(
      globalMessageNumber: 0,
      fields: [(7, 4, .string)])
    #expect(throws: FITWriterError.valueSizeMismatch(
      fieldNumber: 7, expected: 4, actual: 5
    )) {
      try writer.write(localType: local, values: [.string("test")])
    }
  }

  @Test func writerRejectsTooManyLocalTypes() throws {
    var writer = FITWriter()
    for index in 0..<16 {
      _ = try writer.define(
        globalMessageNumber: UInt16(index),
        fields: [(0, 1, .uint8)])
    }
    #expect(throws: FITWriterError.tooManyLocalTypes) {
      try writer.define(globalMessageNumber: 99, fields: [(0, 1, .uint8)])
    }
  }

  @Test func strictDefinitionsRejectUnknownBaseType() throws {
    var payload = Data()
    payload.append(0b0100_0000)
    payload.append(0x00)
    payload.append(0x00)
    payload.append(UInt8(0))
    payload.append(UInt8(0))
    payload.append(1)
    payload.append(0)
    payload.append(1)
    payload.append(0x7F)  // unknown base type

    var header = Data()
    header.append(14)
    header.append(0x10)
    header.append(0x14)
    header.append(0x21)
    let dataSize = UInt32(payload.count)
    header.append(UInt8(dataSize & 0xFF))
    header.append(UInt8((dataSize >> 8) & 0xFF))
    header.append(UInt8((dataSize >> 16) & 0xFF))
    header.append(UInt8((dataSize >> 24) & 0xFF))
    header.append(0x2E)
    header.append(0x46)
    header.append(0x49)
    header.append(0x54)
    let headerCRC = FITCRC.compute(header.prefix(12))
    header.append(UInt8(headerCRC & 0xFF))
    header.append(UInt8((headerCRC >> 8) & 0xFF))

    var file = Data()
    file.append(header)
    file.append(payload)
    let fileCRC = FITCRC.compute(file)
    file.append(UInt8(fileCRC & 0xFF))
    file.append(UInt8((fileCRC >> 8) & 0xFF))

    var options = FITDecodeOptions()
    options.strictDefinitions = true
    #expect(throws: FITError.invalidBaseType(0x7F)) {
      try FITFile(data: file, options: options)
    }
  }

  @Test func parsesDeveloperDataMessages() throws {
    var writer = FITWriter()
    let developerIDLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.developerDataID,
      fields: [
        (FITDeveloperDataIDField.developerDataIndex, 1, .uint8),
        (FITDeveloperDataIDField.developerId, 2, .byte),
        (FITDeveloperDataIDField.applicationId, 4, .byte),
      ])
    try writer.write(
      localType: developerIDLocal,
      values: [
        .uint8(1),
        .bytes([42, 43]),
        .bytes([0x01, 0xFF, 0x03, 0x04]),
      ])

    let developerDefinitionLocal = try writer.define(
      globalMessageNumber: FITGlobalMessage.fieldDescription,
      fields: [
        (FITFieldDescriptionField.developerDataIndex, 1, .uint8),
        (FITFieldDescriptionField.fieldDefinitionNumber, 1, .uint8),
        (FITFieldDescriptionField.fitBaseTypeId, 1, .uint8),
        (FITFieldDescriptionField.fieldName, 8, .string),
        (FITFieldDescriptionField.units, 6, .string),
      ])
    try writer.write(
      localType: developerDefinitionLocal,
      values: [
        .uint8(1),
        .uint8(0),
        .uint8(BaseType.float32.rawValue),
        .string("power"),
        .string("watts"),
      ])

    let fit = try FITFile(data: writer.finishData())
    let developerID = try #require(fit.developerDataIDs[1])
    #expect(developerID.developerId == [42, 43])
    #expect(developerID.applicationId == [0x01, 0xFF, 0x03, 0x04])

    let key = DeveloperFieldKey(developerDataIndex: 1, fieldDefinitionNumber: 0)
    let fieldDefinition = try #require(fit.developerFieldDefinitions[key])
    #expect(fieldDefinition.fieldName == "power")
    #expect(fieldDefinition.units == "watts")
    #expect(fieldDefinition.baseType == .float32)
  }
}
