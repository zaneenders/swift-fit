import SwiftFit

/// One measured lap. FIT timestamps have second resolution, durations have millisecond resolution.
public struct FITActivityLap: Sendable {
  public var startTime: UInt32
  public var endTime: UInt32
  public var elapsedMilliseconds: UInt32
  public var timerMilliseconds: UInt32
  public var distanceMeters: Double?
  public var points: [FITTrackPoint]

  public init(
    startTime: UInt32, endTime: UInt32, elapsedMilliseconds: UInt32,
    timerMilliseconds: UInt32, distanceMeters: Double? = nil, points: [FITTrackPoint]
  ) {
    self.startTime = startTime
    self.endTime = endTime
    self.elapsedMilliseconds = elapsedMilliseconds
    self.timerMilliseconds = timerMilliseconds
    self.distanceMeters = distanceMeters
    self.points = points
  }
}

public struct FITActivitySession: Sendable {
  public var sport: FITSport?
  public var subSport: FITSubSport?
  public var laps: [FITActivityLap]

  public init(sport: FITSport? = nil, subSport: FITSubSport? = nil, laps: [FITActivityLap]) {
    self.sport = sport
    self.subSport = subSport
    self.laps = laps
  }
}

public enum FITActivityEncoder {
  /// Write one activity in chronological order. Laps within a session share boundary timestamps.
  public static func encode(
    sessions: [FITActivitySession], localTimestamp: UInt32? = nil,
    useCompressedTimestamps: Bool = false
  ) throws(FITWriterError) -> [UInt8] {
    guard let first = sessions.first?.laps.first, sessions.count <= 0x1000,
      localTimestamp != UInt32.max
    else { throw .invalidActivity }

    var writer = FITWriter()
    writer.useCompressedTimestamps = useCompressedTimestamps
    let fileID = try writer.define(
      globalMessageNumber: FITGlobalMessage.fileID,
      fields: [
        (FITFileIDField.type, 1, .enumType), (FITFileIDField.manufacturer, 2, .uint16),
        (FITFileIDField.timeCreated, 4, .uint32),
      ])
    try writer.write(
      localType: fileID,
      values: [
        .enumType(FITFileType.activity.rawValue), .uint16(FITManufacturer.development.rawValue),
        .uint32(first.startTime),
      ])

    let record = try writer.define(
      globalMessageNumber: FITGlobalMessage.record,
      fields: [
        (FITRecordField.timestamp, 4, .uint32), (FITRecordField.positionLat, 4, .sint32),
        (FITRecordField.positionLong, 4, .sint32), (FITRecordField.enhancedAltitude, 4, .uint32),
        (FITRecordField.heartRate, 1, .uint8), (FITRecordField.distance, 4, .uint32),
        (FITRecordField.enhancedSpeed, 4, .uint32), (FITRecordField.altitude, 2, .uint16),
        (FITRecordField.speed, 2, .uint16),
      ])
    // Keep summary and event definitions outside the compressed timestamp slots.
    let lapType = try writer.define(
      globalMessageNumber: FITGlobalMessage.lap,
      localType: 4,
      fields: [
        (FITLapField.messageIndex, 2, .uint16), (FITLapField.startTime, 4, .uint32),
        (FITLapField.timestamp, 4, .uint32),
        (FITLapField.totalElapsedTime, 4, .uint32), (FITLapField.totalTimerTime, 4, .uint32),
        (FITLapField.totalDistance, 4, .uint32), (FITLapField.sport, 1, .enumType),
        (FITLapField.subSport, 1, .enumType),
      ])
    let sessionType = try writer.define(
      globalMessageNumber: FITGlobalMessage.session,
      localType: 5,
      fields: [
        (FITSessionField.messageIndex, 2, .uint16), (FITSessionField.startTime, 4, .uint32),
        (FITSessionField.timestamp, 4, .uint32),
        (FITSessionField.totalElapsedTime, 4, .uint32), (FITSessionField.totalTimerTime, 4, .uint32),
        (FITSessionField.totalDistance, 4, .uint32), (FITSessionField.sport, 1, .enumType),
        (FITSessionField.subSport, 1, .enumType),
        (FITSessionField.firstLapIndex, 2, .uint16), (FITSessionField.numLaps, 2, .uint16),
      ])
    let event = try writer.define(
      globalMessageNumber: FITGlobalMessage.event,
      localType: 6,
      fields: [
        (FITEventField.timestamp, 4, .uint32), (FITEventField.event, 1, .enumType),
        (FITEventField.eventType, 1, .enumType),
      ])

    var lapIndex = 0
    var pointIndex = 0
    var endTime = first.startTime
    var activityTimer: UInt64 = 0
    for (sessionIndex, session) in sessions.enumerated() {
      guard let start = session.laps.first?.startTime, start >= endTime,
        session.sport?.rawValue != 255, session.subSport?.rawValue != 255,
        session.laps.count <= 0x1000 - lapIndex
      else { throw .invalidSession(sessionIndex) }
      endTime = start
      let firstLapIndex = lapIndex
      var elapsed: UInt64 = 0
      var timer: UInt64 = 0
      var distance: UInt64? = 0
      let sport = session.sport.map { Value.enumType($0.rawValue) } ?? .invalid
      let subSport = session.subSport.map { Value.enumType($0.rawValue) } ?? .invalid
      // A paused lap's totals do not tell us when the pauses occurred.
      let continuous = session.laps.allSatisfy { $0.timerMilliseconds == $0.elapsedMilliseconds }
      if continuous {
        try writer.write(
          localType: event,
          values: [.uint32(start), .enumType(FITEvent.timer.rawValue), .enumType(FITEventType.start.rawValue)])
      }
      for lap in session.laps {
        guard lap.startTime == endTime, lap.endTime >= lap.startTime, lap.endTime != .max,
          lap.timerMilliseconds <= lap.elapsedMilliseconds, lap.elapsedMilliseconds != .max,
          elapsedMatchesTimestamps(Int64(lap.elapsedMilliseconds), start: lap.startTime, end: lap.endTime)
        else { throw .invalidLap(lapIndex) }
        let lapDistance = lap.distanceMeters.flatMap { scaled($0, by: 100) }
        guard lap.distanceMeters == nil || lapDistance != nil else { throw .invalidLap(lapIndex) }

        var previous = lap.startTime
        for point in lap.points {
          guard let time = point.timestamp, time >= previous, time <= lap.endTime else {
            throw .invalidRecordField(point: pointIndex, number: FITField.timestamp)
          }
          try writer.write(localType: record, values: try recordValues(point, time: time, index: pointIndex))
          previous = time
          pointIndex += 1
        }
        try writer.write(
          localType: lapType,
          values: [
            .uint16(UInt16(lapIndex)), .uint32(lap.startTime), .uint32(lap.endTime),
            .uint32(lap.elapsedMilliseconds), .uint32(lap.timerMilliseconds),
            lapDistance.map(Value.uint32) ?? .invalid, sport, subSport,
          ])
        endTime = lap.endTime
        elapsed += UInt64(lap.elapsedMilliseconds)
        timer += UInt64(lap.timerMilliseconds)
        if let subtotal = distance, let lapDistance {
          distance = subtotal + UInt64(lapDistance)
        } else {
          distance = nil
        }
        lapIndex += 1
      }
      if continuous {
        try writer.write(
          localType: event,
          values: [.uint32(endTime), .enumType(FITEvent.timer.rawValue), .enumType(FITEventType.stopAll.rawValue)])
      }
      guard elapsed < UInt32.max, timer < UInt32.max, (distance ?? 0) < UInt32.max,
        elapsedMatchesTimestamps(Int64(elapsed), start: start, end: endTime)
      else {
        throw .invalidSession(sessionIndex)
      }
      try writer.write(
        localType: sessionType,
        values: [
          .uint16(UInt16(sessionIndex)), .uint32(start), .uint32(endTime),
          .uint32(UInt32(elapsed)), .uint32(UInt32(timer)), distance.map { .uint32(UInt32($0)) } ?? .invalid,
          sport, subSport,
          .uint16(UInt16(firstLapIndex)), .uint16(UInt16(session.laps.count)),
        ])
      activityTimer += timer
    }
    guard pointIndex > 0, activityTimer < UInt32.max else { throw .invalidActivity }
    let activity = try writer.define(
      globalMessageNumber: FITGlobalMessage.activity,
      localType: 7,
      fields: [
        (FITActivityField.timestamp, 4, .uint32), (FITActivityField.totalTimerTime, 4, .uint32),
        (FITActivityField.numSessions, 2, .uint16), (FITActivityField.localTimestamp, 4, .uint32),
      ])
    try writer.write(
      localType: activity,
      values: [
        .uint32(endTime), .uint32(UInt32(activityTimer)), .uint16(UInt16(sessions.count)),
        localTimestamp.map(Value.uint32) ?? .invalid,
      ])
    return try writer.finish()
  }

  private static func elapsedMatchesTimestamps(_ elapsed: Int64, start: UInt32, end: UInt32) -> Bool {
    let wallMilliseconds = (Int64(end) - Int64(start)) * 1000
    // The fractional parts of the start and end timestamps are unavailable.
    return abs(wallMilliseconds - elapsed) < 1000
  }

  private static func scaled(_ value: Double, by scale: Double) -> UInt32? {
    guard value >= 0, let raw = UInt32(exactly: (value * scale).rounded()), raw != .max else { return nil }
    return raw
  }

  private static func recordValues(_ point: FITTrackPoint, time: UInt32, index: Int) throws(FITWriterError) -> [Value] {
    let scale = 2_147_483_648.0 / 180.0
    var values: [Value] = [.uint32(time)] + Array(repeating: .invalid, count: 8)
    if let lat = point.lat {
      guard abs(lat) <= 90, let raw = Int32(exactly: (lat * scale).rounded()) else {
        throw .invalidRecordField(point: index, number: FITRecordField.positionLat)
      }
      values[1] = .sint32(raw)
    }
    if let lon = point.lon {
      guard abs(lon) <= 180 else { throw .invalidRecordField(point: index, number: FITRecordField.positionLong) }
      let raw = (lon * scale).rounded()
      // At the antimeridian +180 and -180 identify the same meridian. Int32.max is reserved.
      values[2] = .sint32(raw >= Double(Int32.max) ? Int32.min : Int32(raw))
    }
    if let altitude = point.altitudeMeters {
      guard let raw = scaled(altitude + 500, by: 5) else {
        throw .invalidRecordField(point: index, number: FITRecordField.enhancedAltitude)
      }
      values[3] = .uint32(raw)
      if raw < UInt16.max { values[7] = .uint16(UInt16(raw)) }
    }
    if let hr = point.heartRate {
      guard hr != .max else { throw .invalidRecordField(point: index, number: FITRecordField.heartRate) }
      values[4] = .uint8(hr)
    }
    if let distance = point.distanceMeters {
      guard let raw = scaled(distance, by: 100) else {
        throw .invalidRecordField(point: index, number: FITRecordField.distance)
      }
      values[5] = .uint32(raw)
    }
    if let speed = point.speedMps {
      guard let raw = scaled(speed, by: 1000) else {
        throw .invalidRecordField(point: index, number: FITRecordField.enhancedSpeed)
      }
      values[6] = .uint32(raw)
      if raw < UInt16.max { values[8] = .uint16(UInt16(raw)) }
    }
    guard
      point.lat != nil || point.lon != nil || point.altitudeMeters != nil || point.heartRate != nil
        || point.speedMps != nil || point.distanceMeters != nil
    else { throw .emptyRecord(index) }
    return values
  }
}
