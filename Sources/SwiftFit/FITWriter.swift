public enum FITProtocolVersion: UInt8, Sendable {
  case v1 = 0x10
  case v2 = 0x20
}

public struct FITWriter: Sendable {
  private var data: [UInt8] = []
  private var definitions: [UInt8: LocalTypeDef] = [:]
  /// Maps each compressed wire local type to the handle of its full definition.
  private var compressedDefinitions: [UInt8: UInt8] = [:]
  private var lastTimestamp: UInt32?

  /// Profile used to produce these definitions.
  public var profileVersion: UInt16 = fitProfileVersion
  public let protocolVersion: FITProtocolVersion
  /// Use compressed timestamp headers when a spare local type is available.
  public var useCompressedTimestamps: Bool = false

  public init(protocolVersion: FITProtocolVersion = .v2) {
    self.protocolVersion = protocolVersion
  }

  // MARK: - Definition

  /// Register a definition message and return its local message type handle.
  /// Pass an existing local type (0–15) to replace its active definition.
  @discardableResult
  public mutating func define(
    globalMessageNumber: UInt16,
    localType: UInt8? = nil,
    fields: [(number: UInt8, size: Int, baseType: BaseType)] = [],
    developerFields: [(
      number: UInt8, size: Int, developerDataIndex: UInt8, baseType: BaseType
    )] = []
  ) throws(FITWriterError) -> UInt8 {
    guard developerFields.isEmpty || protocolVersion == .v2 else { throw .requiresProtocol2 }
    guard fields.count <= 255 else { throw .tooManyFields(fields.count) }
    guard developerFields.count <= 255 else { throw .tooManyFields(developerFields.count) }

    var nativeNumbers: Set<UInt8> = []
    for field in fields {
      guard field.number != 255, nativeNumbers.insert(field.number).inserted else {
        throw .invalidFieldNumber(field.number)
      }
    }
    var developerKeys: Set<DeveloperFieldKey> = []
    for field in developerFields {
      let key = DeveloperFieldKey(developerDataIndex: field.developerDataIndex, fieldDefinitionNumber: field.number)
      guard field.number != 255, field.developerDataIndex != 255, developerKeys.insert(key).inserted else {
        throw .invalidDeveloperField(key)
      }
    }

    let allFields = fields + developerFields.map { ($0.number, $0.size, $0.baseType) }
    for field in allFields {
      guard (1...255).contains(field.size), field.baseType.size > 0,
        field.size.isMultiple(of: field.baseType.size)
      else { throw .invalidFieldSize(field.size) }
      if protocolVersion == .v1, [.sint64, .uint64, .uint64z].contains(field.baseType) {
        throw .requiresProtocol2
      }
    }

    let local: UInt8
    if let localType {
      guard localType < 16 else { throw .invalidLocalType(localType) }
      local = localType
    } else {
      guard let free = (UInt8(0)..<16).first(where: { definitions[$0] == nil }) else {
        throw .tooManyLocalTypes
      }
      local = free
    }
    let def = LocalTypeDef(
      globalMessageNumber: globalMessageNumber,
      fields: fields, devFields: developerFields)
    compressedDefinitions.removeValue(forKey: local)
    if let alias = compressedDefinitions.first(where: { $0.value == local })?.key {
      compressedDefinitions.removeValue(forKey: alias)
    }
    emitDefinition(def, localType: local)
    definitions[local] = def
    return local
  }

  private mutating func emitDefinition(_ def: LocalTypeDef, localType: UInt8, skipTimestamp: Bool = false) {
    let fields = skipTimestamp ? def.fields.filter { $0.number != FITField.timestamp } : def.fields
    let hasDev = !def.devFields.isEmpty
    data.append(0x40 | (hasDev ? 0x20 : 0) | localType)
    data.append(0)  // reserved
    data.append(0)  // little-endian architecture
    appendUInt16LE(def.globalMessageNumber)
    data.append(UInt8(fields.count))
    for field in fields {
      data.append(contentsOf: [field.number, UInt8(field.size), field.baseType.rawValue])
    }
    if hasDev {
      data.append(UInt8(def.devFields.count))
      for field in def.devFields {
        data.append(contentsOf: [field.number, UInt8(field.size), field.developerDataIndex])
      }
    }
  }

  // MARK: - Data

  /// Write a data message for the given local message type.
  public mutating func write(localType: UInt8, values: [Value]) throws(FITWriterError) {
    guard let def = definitions[localType] else {
      throw FITWriterError.unknownLocalType(localType)
    }
    let allFields =
      def.fields
      + def.devFields.map {
        (number: $0.number, size: $0.size, baseType: $0.baseType)
      }
    guard values.count <= allFields.count else {
      throw FITWriterError.tooManyValues(expected: allFields.count, actual: values.count)
    }
    for (value, field) in zip(values, allFields) {
      try validate(value: value, for: field)
    }

    var timestamp: UInt32?
    var compressedHeader: UInt8?
    if let index = def.fields.firstIndex(where: { $0.number == FITField.timestamp }), index < values.count {
      let first: Value?
      if case .array(let elements) = values[index] { first = elements.first } else { first = values[index] }
      switch first {
      case .uint32(let time) where time != .max: timestamp = time
      case .uint32z(let time) where time != 0: timestamp = time
      default: break
      }
      if useCompressedTimestamps, localType < 4, def.fields.count > 1,
        def.fields[index].baseType == .uint32, def.fields[index].size == 4,
        let timestamp, let lastTimestamp, timestamp >= lastTimestamp, timestamp - lastTimestamp < 32,
        let alias = compressedLocalType(for: localType, definition: def)
      {
        compressedHeader = 0x80 | (alias << 5) | UInt8(timestamp & 0x1F)
      }
    }
    data.append(compressedHeader ?? localType)
    writeFieldValues(def: def, values: values, skipTimestamp: compressedHeader != nil)
    if let timestamp { lastTimestamp = timestamp }
  }

  private mutating func compressedLocalType(for local: UInt8, definition: LocalTypeDef) -> UInt8? {
    if let alias = compressedDefinitions.first(where: { $0.value == local })?.key { return alias }
    // Start at the high end so automatically allocated handles can fill from zero.
    guard
      let alias = (UInt8(0)..<4).reversed().first(where: {
        definitions[$0] == nil && compressedDefinitions[$0] == nil
      })
    else { return nil }
    emitDefinition(definition, localType: alias, skipTimestamp: true)
    compressedDefinitions[alias] = local
    return alias
  }

  // MARK: - Finish

  /// Finalise the file, returning the complete FIT file bytes (header + data + CRC).
  public consuming func finish() throws(FITWriterError) -> [UInt8] {
    guard let dataSize = UInt32(exactly: data.count), data.count <= Int.max - 16 else {
      throw .fileTooLarge
    }

    var header: [UInt8] = []
    header.reserveCapacity(14)
    header.append(14)
    header.append(protocolVersion.rawValue)
    header.append(UInt8(profileVersion & 0xFF))
    header.append(UInt8((profileVersion >> 8) & 0xFF))
    writeUInt32LE(dataSize, to: &header)
    header.append(0x2E)
    header.append(0x46)
    header.append(0x49)
    header.append(0x54)

    let headerCRC = FITCRC.compute(header.prefix(12))
    header.append(UInt8(headerCRC & 0xFF))
    header.append(UInt8((headerCRC >> 8) & 0xFF))

    var file: [UInt8] = []
    file.reserveCapacity(header.count &+ data.count &+ 2)
    file.append(contentsOf: header)
    file.append(contentsOf: data)

    let fileCRC = FITCRC.compute(file)
    file.append(UInt8(fileCRC & 0xFF))
    file.append(UInt8((fileCRC >> 8) & 0xFF))

    return file
  }

  // MARK: - Internal helpers

  private func validate(
    value: Value,
    for field: (number: UInt8, size: Int, baseType: BaseType)
  ) throws(FITWriterError) {
    if case .array(let elements) = value {
      let width = field.baseType.size
      guard field.baseType != .string, field.baseType != .byte else {
        throw .valueTypeMismatch(fieldNumber: field.number, expected: field.baseType)
      }
      guard elements.count == field.size / width else {
        throw .valueSizeMismatch(fieldNumber: field.number, expected: field.size, actual: elements.count * width)
      }
      for element in elements {
        try validateScalar(element, for: (field.number, width, field.baseType))
      }
      return
    }
    try validateScalar(value, for: field)
  }

  private func validateScalar(
    _ value: Value, for field: (number: UInt8, size: Int, baseType: BaseType)
  ) throws(FITWriterError) {
    let valueType: BaseType
    let encodedSize: Int
    let variableWidth: Bool
    switch value {
    case .enumType: (valueType, encodedSize, variableWidth) = (.enumType, 1, false)
    case .sint8: (valueType, encodedSize, variableWidth) = (.sint8, 1, false)
    case .uint8: (valueType, encodedSize, variableWidth) = (.uint8, 1, false)
    case .sint16: (valueType, encodedSize, variableWidth) = (.sint16, 2, false)
    case .uint16: (valueType, encodedSize, variableWidth) = (.uint16, 2, false)
    case .sint32: (valueType, encodedSize, variableWidth) = (.sint32, 4, false)
    case .uint32: (valueType, encodedSize, variableWidth) = (.uint32, 4, false)
    case .float32: (valueType, encodedSize, variableWidth) = (.float32, 4, false)
    case .float64: (valueType, encodedSize, variableWidth) = (.float64, 8, false)
    case .uint8z: (valueType, encodedSize, variableWidth) = (.uint8z, 1, false)
    case .uint16z: (valueType, encodedSize, variableWidth) = (.uint16z, 2, false)
    case .uint32z: (valueType, encodedSize, variableWidth) = (.uint32z, 4, false)
    case .byte: (valueType, encodedSize, variableWidth) = (.byte, 1, false)
    case .sint64: (valueType, encodedSize, variableWidth) = (.sint64, 8, false)
    case .uint64: (valueType, encodedSize, variableWidth) = (.uint64, 8, false)
    case .uint64z: (valueType, encodedSize, variableWidth) = (.uint64z, 8, false)
    case .string(let string):
      (valueType, encodedSize, variableWidth) = (.string, string.utf8.count + 1, true)
    case .bytes(let bytes):
      (valueType, encodedSize, variableWidth) = (.byte, bytes.count, true)
    case .array: throw .valueTypeMismatch(fieldNumber: field.number, expected: field.baseType)
    case .invalid: return
    }
    guard valueType == field.baseType else {
      throw FITWriterError.valueTypeMismatch(
        fieldNumber: field.number, expected: field.baseType)
    }
    guard variableWidth ? encodedSize <= field.size : encodedSize == field.size else {
      throw FITWriterError.valueSizeMismatch(
        fieldNumber: field.number, expected: field.size, actual: encodedSize)
    }
  }

  private mutating func writeFieldValues(
    def: LocalTypeDef,
    values: [Value],
    skipTimestamp: Bool
  ) {
    var valueIndex = 0
    for field in def.fields {
      if skipTimestamp, field.number == FITField.timestamp {
        valueIndex &+= 1
        continue
      }
      let value = valueIndex < values.count ? values[valueIndex] : .invalid
      encodeValue(value, size: field.size, baseType: field.baseType)
      valueIndex &+= 1
    }
    for field in def.devFields {
      let value = valueIndex < values.count ? values[valueIndex] : .invalid
      encodeValue(value, size: field.size, baseType: field.baseType)
      valueIndex &+= 1
    }
  }

  private mutating func appendUInt16LE(_ value: UInt16) {
    data.append(UInt8(value & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
  }

  private func writeUInt32LE(_ value: UInt32, to buf: inout [UInt8]) {
    buf.append(UInt8(value & 0xFF))
    buf.append(UInt8((value >> 8) & 0xFF))
    buf.append(UInt8((value >> 16) & 0xFF))
    buf.append(UInt8((value >> 24) & 0xFF))
  }

  private mutating func appendUInt32LE(_ value: UInt32) {
    writeUInt32LE(value, to: &data)
  }

  private mutating func appendUInt64LE(_ value: UInt64) {
    data.append(UInt8(value & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
    data.append(UInt8((value >> 16) & 0xFF))
    data.append(UInt8((value >> 24) & 0xFF))
    data.append(UInt8((value >> 32) & 0xFF))
    data.append(UInt8((value >> 40) & 0xFF))
    data.append(UInt8((value >> 48) & 0xFF))
    data.append(UInt8((value >> 56) & 0xFF))
  }

  private mutating func encodeValue(_ value: Value, size: Int, baseType: BaseType) {
    switch value {
    case .enumType(let v): data.append(v)
    case .uint8(let v): data.append(v)
    case .uint8z(let v): data.append(v)
    case .byte(let v): data.append(v)
    case .array(let elements):
      for element in elements { encodeValue(element, size: baseType.size, baseType: baseType) }
    case .bytes(let bytes):
      for i in 0..<size {
        data.append(i < bytes.count ? bytes[i] : 0xFF)
      }
    case .sint8(let v): data.append(UInt8(bitPattern: v))
    case .uint16(let v): appendUInt16LE(v)
    case .uint16z(let v): appendUInt16LE(v)
    case .sint16(let v): appendUInt16LE(UInt16(bitPattern: v))
    case .uint32(let v): appendUInt32LE(v)
    case .uint32z(let v): appendUInt32LE(v)
    case .sint32(let v): appendUInt32LE(UInt32(bitPattern: v))
    case .float32(let v): appendUInt32LE(v.bitPattern)
    case .float64(let v): appendUInt64LE(v.bitPattern)
    case .uint64(let v): appendUInt64LE(v)
    case .uint64z(let v): appendUInt64LE(v)
    case .sint64(let v): appendUInt64LE(UInt64(bitPattern: v))
    case .string(let s):
      var strData = [UInt8](s.utf8)
      strData.append(0)
      while strData.count < size { strData.append(0) }
      data.append(contentsOf: strData.prefix(size))
    case .invalid:
      let elementSize = max(baseType.size, 1)
      for index in 0..<size {
        let shift = UInt64((index % elementSize) * 8)
        data.append(UInt8(truncatingIfNeeded: baseType.invalidValue >> shift))
      }
    }
  }
}

/// Internal: stored definition for a local message type.
private struct LocalTypeDef: Sendable {
  let globalMessageNumber: UInt16
  let fields: [(number: UInt8, size: Int, baseType: BaseType)]
  let devFields:
    [(
      number: UInt8, size: Int, developerDataIndex: UInt8, baseType: BaseType
    )]
}

// MARK: - Foundation convenience

#if canImport(Foundation)
import Foundation

extension FITWriter {
  /// Finalise and return `Data` instead of `[UInt8]`.
  public consuming func finishData() throws(FITWriterError) -> Data {
    Data(try finish())
  }
}
#endif
