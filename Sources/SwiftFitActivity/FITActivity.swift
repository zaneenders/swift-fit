import SwiftFit

public struct FITTrackPoint: Sendable {
  public let lat: Double?
  public let lon: Double?
  public let altitudeMeters: Double?
  public let heartRate: UInt8?
  public let speedMps: Double?
  public let distanceMeters: Double?
  public let timestamp: UInt32?

  public init(
    lat: Double?,
    lon: Double?,
    altitudeMeters: Double?,
    heartRate: UInt8?,
    speedMps: Double?,
    distanceMeters: Double?,
    timestamp: UInt32?
  ) {
    self.lat = lat
    self.lon = lon
    self.altitudeMeters = altitudeMeters
    self.heartRate = heartRate
    self.speedMps = speedMps
    self.distanceMeters = distanceMeters
    self.timestamp = timestamp
  }
}

/// A projection of an activity. The decoded file retains every message and developer field.
public struct FITActivitySummary: Sendable {
  public let file: FITFile
  public let points: [FITTrackPoint]
  public let sessions: [Message]
  public let laps: [Message]

  /// A single sport is meaningful only for a single-session summary.
  public var sport: FITSport? {
    guard sessions.count == 1 else { return nil }
    return sessions[0].enumField(number: FITSessionField.sport).map(FITSport.init(rawValue:))
  }

  public var subSport: FITSubSport? {
    guard sessions.count == 1 else { return nil }
    return sessions[0].enumField(number: FITSessionField.subSport).map(FITSubSport.init(rawValue:))
  }

  public var sessionDistanceMeters: Double? {
    guard !sessions.isEmpty else { return nil }
    var meters = 0.0
    for session in sessions {
      guard let raw = session.uint32Field(number: FITSessionField.totalDistance) else { return nil }
      meters += Double(raw) / 100.0
    }
    return meters
  }
}

public enum FITActivityParser {
  private static let semicircleScale = 180.0 / 2_147_483_648.0

  public static func parse(
    bytes: [UInt8],
    options: FITDecodeOptions = FITDecodeOptions()
  ) throws(FITError) -> FITActivitySummary {
    parse(try FITFile(bytes: bytes, options: options))
  }

  public static func parse(_ fit: FITFile) -> FITActivitySummary {
    var points: [FITTrackPoint] = []
    points.reserveCapacity(fit.messages.count / 4)

    var distanceTicks: UInt64 = 0  // Accumulated distance in sixteenths of a metre.
    for message in fit.messages where message.globalMessageNumber == FITGlobalMessage.record {
      guard let point = recordPoint(from: message, distanceTicks: &distanceTicks) else { continue }
      points.append(point)
    }

    return FITActivitySummary(
      file: fit, points: points,
      sessions: fit.messages.filter { $0.globalMessageNumber == FITGlobalMessage.session },
      laps: fit.messages.filter { $0.globalMessageNumber == FITGlobalMessage.lap })
  }

  private static func recordPoint(from message: Message, distanceTicks: inout UInt64) -> FITTrackPoint? {
    let timestamp = message.uint32Field(number: FITRecordField.timestamp)

    let latitude = message.sint32Field(number: FITRecordField.positionLat).flatMap { raw -> Double? in
      let degrees = Double(raw) * semicircleScale
      return abs(degrees) <= 90 ? degrees : nil
    }
    let longitude = message.sint32Field(number: FITRecordField.positionLong).map { Double($0) * semicircleScale }
    let rawAltitude =
      message.uint32Field(number: FITRecordField.enhancedAltitude)
      ?? message.uint16Field(number: FITRecordField.altitude).map(UInt32.init)
    let altitude = rawAltitude.map { Double($0) / 5 - 500 }

    let heartRate = message.uint8Field(number: FITRecordField.heartRate)

    let packed = packedSpeedDistance(from: message)
    let rawSpeed =
      message.uint32Field(number: FITRecordField.enhancedSpeed)
      ?? message.uint16Field(number: FITRecordField.speed).map(UInt32.init)
    let speedMps = rawSpeed.map { Double($0) / 1000 } ?? packed.speed.map { Double($0) / 100 }

    let distanceMeters: Double?
    if let raw = message.uint32Field(number: FITRecordField.distance) {
      distanceTicks = UInt64(raw) * 16 / 100
      distanceMeters = Double(raw) / 100
    } else if let lowBits = packed.distance {
      // Only the low 12 bits are transmitted. The modular delta handles rollover.
      distanceTicks += (UInt64(lowBits) &- distanceTicks) & 0xFFF
      distanceMeters = Double(distanceTicks) / 16
    } else {
      distanceMeters = nil
    }

    guard
      latitude != nil || longitude != nil || altitude != nil
        || timestamp != nil
        || heartRate != nil
        || speedMps != nil
        || distanceMeters != nil
    else { return nil }

    return FITTrackPoint(
      lat: latitude,
      lon: longitude,
      altitudeMeters: altitude,
      heartRate: heartRate,
      speedMps: speedMps,
      distanceMeters: distanceMeters,
      timestamp: timestamp
    )
  }

  private static func packedSpeedDistance(from message: Message) -> (speed: UInt16?, distance: UInt16?) {
    guard let field = message.field(number: FITRecordField.compressedSpeedDistance), field.baseType == .byte,
      field.values.count >= 2, case .byte(let low) = field.values[0], case .byte(let middle) = field.values[1]
    else { return (nil, nil) }

    let speed = UInt16(low) | UInt16(middle & 0x0F) << 8
    guard field.values.count >= 3, case .byte(let high) = field.values[2] else { return (speed, nil) }
    return (speed, UInt16(middle >> 4) | UInt16(high) << 4)
  }
}
