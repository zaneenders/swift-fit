/// Internal decoder for FIT data. Reads the header, definitions, data messages,
/// and trailing CRC from a byte buffer.
///
/// `~Copyable` ensures the decoder has unique ownership of its state throughout
/// the decode. This prevents accidental buffer duplication and enables the compiler
/// to eliminate retain/release traffic on the hot path.
struct FITDecoder: ~Copyable {
  /// The raw bytes. Stored as `[UInt8]` so Foundation-free callers can pass
  /// the buffer directly; the decoder borrows from it.
  let bytes: [UInt8]
  let options: FITDecodeOptions
  let fileStart: Int
  var cursor: Int
  var limit: Int

  var header: Header = .init(
    headerSize: 0, protocolVersion: 0,
    profileVersion: 0, dataSize: 0,
    signature: 0, storedCRC: nil)
  var fileCRC: UInt16 = 0
  var fileCRCComputed: UInt16 = 0
  var fileCRCValid: Bool = false
  var headerCRCComputed: UInt16 = 0
  var headerCRCValid: Bool?

  /// Active definition messages keyed by local message type (0–15).
  var definitions: [UInt8: DefinitionMessage] = [:]
  /// Developer field types declared by field_description messages already read.
  var developerFieldBaseTypes: [DeveloperFieldKey: BaseType] = [:]
  /// Last full timestamp used to expand compressed timestamp headers.
  var lastTimestamp: UInt32?

  /// Create a decoder that takes ownership of `bytes`.
  init(bytes: consuming [UInt8], at start: Int = 0, options: FITDecodeOptions = FITDecodeOptions()) {
    self.fileStart = start
    self.cursor = start
    self.limit = bytes.count
    self.bytes = bytes
    self.options = options
  }

  // MARK: - Byte access (inlined, borrows from buffer to avoid copies)

  /// Advance cursor and return the byte at the new position.
  @inline(__always)
  mutating func _readU8Advance() throws(FITError) -> UInt8 {
    guard cursor < limit else { throw FITError.truncated }
    let b = bytes[cursor]
    cursor &+= 1
    return b
  }

  /// Read a little-endian `FixedWidthInteger` directly from the byte buffer
  /// without any intermediate heap allocation.
  @inline(__always)
  mutating func _readIntLE<T: FixedWidthInteger>(
    _ type: T.Type
  ) throws(FITError) -> T {
    let n = MemoryLayout<T>.size
    guard n <= limit - cursor else { throw FITError.truncated }
    var value: T = 0
    for index in 0..<n {
      value |= T(bytes[cursor &+ index]) << T(index &* 8)
    }
    cursor &+= n
    return value
  }

  /// Read a big-endian `FixedWidthInteger` directly from the byte buffer
  /// without any intermediate heap allocation.
  @inline(__always)
  mutating func _readIntBE<T: FixedWidthInteger>(
    _ type: T.Type
  ) throws(FITError) -> T {
    let n = MemoryLayout<T>.size
    guard n <= limit - cursor else { throw FITError.truncated }
    var v: T = 0
    for i in cursor..<(cursor &+ n) {
      v = (v << 8) | T(bytes[i])
    }
    cursor &+= n
    return v
  }

  @inline(__always)
  mutating func _readU16(_ bigEndian: Bool) throws(FITError) -> UInt16 {
    bigEndian ? try _readIntBE(UInt16.self) : try _readIntLE(UInt16.self)
  }
  @inline(__always)
  mutating func _readU32(_ bigEndian: Bool) throws(FITError) -> UInt32 {
    bigEndian ? try _readIntBE(UInt32.self) : try _readIntLE(UInt32.self)
  }

  // MARK: - Header

  mutating func readFileHeader() throws(FITError) {
    guard bytes.count - cursor >= 12 else { throw FITError.truncated }
    let headerSize = bytes[cursor]
    guard headerSize == 12 || headerSize == 14 else { throw FITError.truncated }
    let size = try _readU8Advance()
    let proto = try _readU8Advance()
    let profile = try _readU16(false)
    let dataSize = try _readU32(false)
    // ".FIT" stored little-endian as UInt32 == 0x5449462E.
    let signature = try _readIntLE(UInt32.self)
    guard signature == 0x5449_462E else {
      throw FITError.invalidHeaderSignature
    }

    var storedCRC: UInt16? = nil
    if size >= 14 { storedCRC = try _readU16(false) }
    self.header = Header(
      headerSize: size, protocolVersion: proto,
      profileVersion: profile, dataSize: dataSize,
      signature: signature, storedCRC: storedCRC)
    guard proto >> 4 <= 2 else { throw .unsupportedProtocolVersion(proto) }

    if size >= 14 {
      headerCRCComputed = FITCRC.compute(bytes[fileStart..<(fileStart + 12)])
      headerCRCValid = storedCRC == 0 ? nil : storedCRC == headerCRCComputed
    } else {
      headerCRCComputed = 0
      headerCRCValid = nil
    }
  }

  // MARK: - Messages

  mutating func readMessages() throws(FITError) -> [Message] {
    var messages: [Message] = []
    guard let size = Int(exactly: header.dataSize), size <= bytes.count - cursor else {
      throw FITError.truncated
    }
    limit = cursor + size
    while cursor < limit {
      let recordHeader = try _readU8Advance()
      let isCompressed = (recordHeader & 0x80) != 0
      if isCompressed {
        // Compressed timestamp header (bit 7 = 1).
        //   bits 6–5:     local mesg type (0–3)
        //   bits 4–0:     time offset
        let localMesgType = (recordHeader >> 5) & 0x03
        guard let def = definitions[localMesgType], let lastTimestamp else {
          throw FITError.invalidRecordHeader(recordHeader)
        }
        let timeOffset = UInt32(recordHeader & 0x1F)
        var compressedTimestamp = (lastTimestamp & 0xFFFF_FFE0) | timeOffset
        if timeOffset < (lastTimestamp & 0x1F) {
          compressedTimestamp &+= 0x20
        }
        let message = try readDataMessage(
          def,
          compressedTimestamp: compressedTimestamp)
        updateDeveloperFieldBaseType(from: message)
        self.lastTimestamp = message.uint32Field(number: FITField.timestamp) ?? compressedTimestamp
        messages.append(message)
      } else {
        // Normal header (bit 7 = 0).
        //   bit 6:        mesg_type (1 = definition, 0 = data)
        //   bit 5:        developer data flag
        //   bits 3–0:     local mesg type
        let isDefinition = (recordHeader & 0x40) != 0
        let localMesgType = recordHeader & 0x0F
        let hasDevData = (recordHeader & 0x20) != 0
        if isDefinition {
          try readDefinitionMessage(
            localMesgType: localMesgType,
            hasDevData: hasDevData)
        } else {
          guard let def = definitions[localMesgType] else {
            throw FITError.invalidRecordHeader(recordHeader)
          }
          let message = try readDataMessage(def)
          updateLastTimestamp(from: message)
          updateDeveloperFieldBaseType(from: message)
          messages.append(message)
        }
      }
    }
    return messages
  }

  // MARK: Definition

  mutating func readDefinitionMessage(
    localMesgType: UInt8,
    hasDevData: Bool
  ) throws(FITError) {
    // Reserved byte
    _ = try _readU8Advance()
    let architecture = try _readU8Advance()
    guard architecture == 0 || architecture == 1 else {
      throw FITError.unsupportedArchitecture
    }
    let bigEndian = architecture == 1
    let globalMessageNumber = try _readU16(bigEndian)
    let nFields = try _readU8Advance()
    var fields: [FieldDefinition] = []
    fields.reserveCapacity(Int(nFields))
    for _ in 0..<nFields {
      let num = try _readU8Advance()
      let size = try _readU8Advance()
      let base = try _readU8Advance()
      let baseType = try resolveBaseType(base)
      fields.append(
        FieldDefinition(
          fieldDefinitionNumber: num,
          size: size, baseType: baseType))
    }
    var devFields: [DeveloperFieldReference] = []
    if hasDevData {
      let nDev = try _readU8Advance()
      for _ in 0..<nDev {
        let num = try _readU8Advance()
        let size = try _readU8Advance()
        let developerDataIndex = try _readU8Advance()
        let key = DeveloperFieldKey(
          developerDataIndex: developerDataIndex,
          fieldDefinitionNumber: num)
        devFields.append(DeveloperFieldReference(key: key, size: size))
      }
    }
    definitions[localMesgType] = DefinitionMessage(
      architecture: architecture,
      globalMessageNumber: globalMessageNumber,
      fields: fields,
      devFields: devFields
    )
  }

  private func resolveBaseType(_ rawValue: UInt8) throws(FITError) -> BaseType {
    if let baseType = BaseType(rawValue: rawValue), baseType != .invalid {
      return baseType
    }
    if options.strictDefinitions {
      throw FITError.invalidBaseType(rawValue)
    }
    return .invalid
  }

  private mutating func updateLastTimestamp(from message: Message) {
    if let timestamp = message.uint32Field(number: FITField.timestamp) {
      lastTimestamp = timestamp
    }
  }

  private mutating func updateDeveloperFieldBaseType(from message: Message) {
    guard message.globalMessageNumber == FITGlobalMessage.fieldDescription,
      let developerDataIndex = message.uint8Field(
        number: FITFieldDescriptionField.developerDataIndex),
      let fieldDefinitionNumber = message.uint8Field(
        number: FITFieldDescriptionField.fieldDefinitionNumber),
      let rawBaseType = message.uint8Field(
        number: FITFieldDescriptionField.fitBaseTypeId),
      let baseType = BaseType(rawValue: rawBaseType)
    else { return }
    developerFieldBaseTypes[
      DeveloperFieldKey(
        developerDataIndex: developerDataIndex,
        fieldDefinitionNumber: fieldDefinitionNumber)
    ] = baseType
  }

  // MARK: Data

  /// Read a data message. Field payloads are decoded by borrowing directly
  /// from the byte buffer — no intermediate `[UInt8]` copies on the hot path.
  mutating func readDataMessage(
    _ def: DefinitionMessage,
    compressedTimestamp: UInt32? = nil
  ) throws(FITError) -> Message {
    let bigEndian = def.architecture == 1
    var fields: [Field] = []
    fields.reserveCapacity(def.fields.count &+ def.devFields.count)
    if let compressedTimestamp, !def.fields.contains(where: { $0.fieldDefinitionNumber == FITField.timestamp }) {
      fields.append(
        Field(
          fieldDefinitionNumber: FITField.timestamp, baseType: .uint32,
          values: [.uint32(compressedTimestamp)]))
    }
    for fd in def.fields {
      if options.useLegacySwiftFitCompressedLayout, fd.fieldDefinitionNumber == FITField.timestamp,
        let compressedTimestamp
      {
        fields.append(
          Field(fieldDefinitionNumber: FITField.timestamp, baseType: .uint32, values: [.uint32(compressedTimestamp)]))
        continue
      }
      let size = Int(fd.size)
      guard size <= limit - cursor else { throw FITError.truncated }
      let values = decodeField(
        bytes, from: cursor, size: size,
        baseType: fd.baseType, bigEndian: bigEndian)
      cursor &+= size
      fields.append(
        Field(
          fieldDefinitionNumber: fd.fieldDefinitionNumber,
          baseType: fd.baseType, values: values,
          developerDataIndex: nil))
    }
    // Developer field values are present whenever the active definition
    // declares dev fields, regardless of the data record's dev flag
    // (Apple Watch omits the flag while still writing the payload).
    for reference in def.devFields {
      let size = Int(reference.size)
      guard size <= limit - cursor else { throw FITError.truncated }
      let baseType = developerFieldBaseTypes[reference.key] ?? .byte
      let values = decodeField(bytes, from: cursor, size: size, baseType: baseType, bigEndian: bigEndian)
      cursor += size
      fields.append(
        Field(
          fieldDefinitionNumber: reference.key.fieldDefinitionNumber,
          baseType: baseType, values: values, developerDataIndex: reference.key.developerDataIndex))
    }
    return Message(
      globalMessageNumber: def.globalMessageNumber,
      fields: fields)
  }
}
