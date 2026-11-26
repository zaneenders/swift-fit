/// Errors that can occur when parsing a FIT file.
public enum FITError: Error, Equatable {
  case invalidHeaderSignature
  case trailingData
  case truncated
  case unsupportedProtocolVersion(UInt8)
  case unsupportedArchitecture
  case invalidRecordHeader(UInt8)
  case invalidBaseType(UInt8)
  case crcMismatch(expected: UInt16, actual: UInt16)
  case headerCRCMismatch(expected: UInt16, actual: UInt16)
}

/// Errors that can occur when writing a FIT file.
public enum FITWriterError: Error, Equatable {
  case unknownLocalType(UInt8)
  case tooManyLocalTypes
  case tooManyFields(Int)
  case invalidFieldSize(Int)
  case invalidFieldNumber(UInt8)
  case invalidDeveloperField(DeveloperFieldKey)
  case tooManyValues(expected: Int, actual: Int)
  case valueTypeMismatch(fieldNumber: UInt8, expected: BaseType)
  case valueSizeMismatch(fieldNumber: UInt8, expected: Int, actual: Int)
  case requiresProtocol2
  case invalidActivity
  case invalidSession(Int)
  case invalidLap(Int)
  case emptyRecord(Int)
  case invalidRecordField(point: Int, number: UInt8)
  case fileTooLarge
  case invalidLocalType(UInt8)
}

/// A decoded FIT file.
public struct FITFile: Sendable {
  public let header: Header
  public let messages: [Message]
  public let fileCRC: UInt16
  /// `true` if the trailing file CRC matches the CRC computed over the
  /// header + data. Some producers (e.g. Apple Watch) write non-standard
  /// CRCs, so a `false` value does not imply a corrupt structure.
  public let fileCRCValid: Bool
  /// `true` if the header CRC matches the CRC computed over the first 12 bytes.
  /// `nil` when the optional checksum was omitted (12-byte header or zero CRC).
  public let headerCRCValid: Bool?
  /// Parsed `developer_data_id` messages keyed by developer data index.
  public let developerDataIDs: [UInt8: DeveloperDataID]
  /// Parsed `field_description` messages keyed by index + field number.
  public let developerFieldDefinitions: [DeveloperFieldKey: DeveloperFieldDefinition]

  /// Decode a FIT file from raw bytes.
  public init(
    bytes: consuming [UInt8],
    options: FITDecodeOptions = FITDecodeOptions()
  ) throws(FITError) {
    self = try bytes.withUnsafeBufferPointer { buffer throws(FITError) in
      try unsafe FITFile(span: buffer.span, options: options)
    }
  }

  /// Decode directly from borrowed contiguous storage. The result owns its messages.
  public init(span: borrowing Span<UInt8>, options: FITDecodeOptions = FITDecodeOptions()) throws(FITError) {
    var decoder = FITDecoder(bytes: span, options: options)
    try self.init(decoder: &decoder)
    guard decoder.cursor == decoder.bytes.count else { throw .trailingData }
  }

  /// Decode every separately checksummed FIT file in a chained stream.
  public static func decodeChain(
    bytes: [UInt8], options: FITDecodeOptions = FITDecodeOptions()
  ) throws(FITError) -> [FITFile] {
    try bytes.withUnsafeBufferPointer { buffer throws(FITError) in
      try unsafe decodeChain(span: buffer.span, options: options)
    }
  }

  public static func decodeChain(
    span: borrowing Span<UInt8>, options: FITDecodeOptions = FITDecodeOptions()
  ) throws(FITError) -> [FITFile] {
    var offset = 0
    var files: [FITFile] = []
    repeat {
      var decoder = FITDecoder(bytes: span, at: offset, options: options)
      files.append(try FITFile(decoder: &decoder))
      offset = decoder.cursor
    } while offset < span.count
    return files
  }

  private init(decoder: inout FITDecoder) throws(FITError) {
    let options = decoder.options
    try decoder.readFileHeader()
    if options.validateHeaderCRC, decoder.headerCRCValid == false, let stored = decoder.header.storedCRC {
      throw FITError.headerCRCMismatch(
        expected: stored,
        actual: decoder.headerCRCComputed)
    }
    self.header = decoder.header
    self.messages = try decoder.readMessages()
    try decoder.readFileCRC()
    self.fileCRC = decoder.fileCRC
    self.fileCRCValid = decoder.fileCRCValid
    self.headerCRCValid = decoder.headerCRCValid
    self.developerDataIDs = DeveloperDataParser.developerDataIDs(from: self.messages)
    self.developerFieldDefinitions = DeveloperDataParser.developerFieldDefinitions(
      from: self.messages)
    if options.validateFileCRC, !decoder.fileCRCValid {
      throw FITError.crcMismatch(
        expected: decoder.fileCRC,
        actual: decoder.fileCRCComputed)
    }
  }
}

#if canImport(Foundation)
import Foundation

extension FITFile {
  /// Decode a FIT file from `Data` when Foundation is available.
  public init(data: Data, options: FITDecodeOptions = FITDecodeOptions()) throws(FITError) {
    try self.init(span: data.span, options: options)
  }
}
#endif
