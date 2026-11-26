/// Standard FIT field number for timestamps.
public enum FITField {
  public static let timestamp: UInt8 = 253
}

/// Seconds between the FIT epoch (1989-12-31 00:00:00 UTC) and Unix epoch.
public let fitEpochOffset: UInt32 = 631_065_600

public enum FITFileType: UInt8, Sendable {
  case activity = 4
}

public enum FITManufacturer: UInt16, Sendable {
  case development = 255
}

/// An open profile value so newer sports survive decoding.
public struct FITSport: RawRepresentable, Hashable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let running = Self(rawValue: 1)
  public static let cycling = Self(rawValue: 2)
  public static let swimming = Self(rawValue: 5)
}

public struct FITSubSport: RawRepresentable, Hashable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let generic = Self(rawValue: 0)
  public static let treadmill = Self(rawValue: 1)
  public static let indoorCycling = Self(rawValue: 6)
}

public enum FITEvent: UInt8, Sendable {
  case timer = 0
}

public enum FITEventType: UInt8, Sendable {
  case start = 0
  case stopAll = 4
}
