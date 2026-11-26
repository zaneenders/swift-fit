/// Options controlling FIT file decoding behavior.
public struct FITDecodeOptions: Sendable {
  /// When `true`, throw `.crcMismatch` if the trailing file CRC does not verify.
  public var validateFileCRC: Bool

  /// When `true`, throw `.headerCRCMismatch` if a 14-byte header CRC does not verify.
  public var validateHeaderCRC: Bool

  /// When `true`, reject definition messages that declare unknown base types.
  public var strictDefinitions: Bool

  /// Read the timestamp-bearing definitions emitted by older SwiftFit compressed writers.
  public var useLegacySwiftFitCompressedLayout: Bool

  public init(
    validateFileCRC: Bool = false,
    validateHeaderCRC: Bool = false,
    strictDefinitions: Bool = true,
    useLegacySwiftFitCompressedLayout: Bool = false
  ) {
    self.validateFileCRC = validateFileCRC
    self.validateHeaderCRC = validateHeaderCRC
    self.useLegacySwiftFitCompressedLayout = useLegacySwiftFitCompressedLayout
    self.strictDefinitions = strictDefinitions
  }
}
