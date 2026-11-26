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

    for message in fit.messages where message.globalMessageNumber == FITGlobalMessage.record {
      guard let point = recordPoint(from: message) else { continue }
      points.append(point)
    }

    return FITActivitySummary(
      file: fit, points: points,
      sessions: fit.messages.filter { $0.globalMessageNumber == FITGlobalMessage.session },
      laps: fit.messages.filter { $0.globalMessageNumber == FITGlobalMessage.lap })
  }

  private static func recordPoint(from message: Message) -> FITTrackPoint? {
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

    let speedMps: Double?
    if let raw = message.uint32Field(number: FITRecordField.enhancedSpeed), raw != 0xFFFF_FFFF {
      speedMps = Double(raw) / 1000.0
    } else if let raw = message.uint16Field(number: FITRecordField.speed), raw != 0xFFFF {
      speedMps = Double(raw) / 1000.0
    } else {
      speedMps = nil
    }

    let distanceMeters: Double?
    if let raw = message.uint32Field(number: FITRecordField.distance) {
      distanceMeters = Double(raw) / 100.0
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

}
