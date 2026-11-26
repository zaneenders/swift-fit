import Foundation
import SwiftFit
import SwiftFitActivity
import Testing

@Suite struct FITActivityEncoderTests {
  @Test func roundTripsEncodedActivity() throws {
    let fitEpoch = Date(timeIntervalSince1970: TimeInterval(fitEpochOffset))
    let startTimestamp = UInt32(fitEpoch.addingTimeInterval(120).timeIntervalSince1970) &- fitEpochOffset

    let lap = FITActivityLap(
      startTime: startTimestamp, endTime: startTimestamp + 1, elapsedMilliseconds: 1000,
      timerMilliseconds: 1000, distanceMeters: 425,
      points: [
        FITTrackPoint(
          lat: 40.7608,
          lon: -111.8910,
          altitudeMeters: 1_300,
          heartRate: 140,
          speedMps: 5.0,
          distanceMeters: 100,
          timestamp: startTimestamp
        ),
        FITTrackPoint(
          lat: 40.7610,
          lon: -111.8900,
          altitudeMeters: 1_305,
          heartRate: 141,
          speedMps: 5.2,
          distanceMeters: 110,
          timestamp: startTimestamp &+ 1
        ),
      ])
    let session = FITActivitySession(sport: .running, subSport: .treadmill, laps: [lap])

    let bytes = try FITActivityEncoder.encode(sessions: [session])
    let decoded = try FITActivityParser.parse(bytes: bytes)

    #expect(decoded.points.count == 2)
    #expect(decoded.sport == .running)
    #expect(decoded.subSport == .treadmill)
    #expect(abs((decoded.sessionDistanceMeters ?? 0) - 425) < 0.01)

    let first = try #require(decoded.points.first)
    #expect(first.timestamp == startTimestamp)
    #expect(abs((first.lat ?? 0) - 40.7608) < 0.0001)
    #expect(abs((first.lon ?? 0) - -111.8910) < 0.0001)
    #expect(abs((first.altitudeMeters ?? 0) - 1_300) < 0.1)
    #expect(first.heartRate == 140)
    #expect(abs((first.speedMps ?? 0) - 5.0) < 0.01)
    #expect(abs((first.distanceMeters ?? 0) - 100) < 0.01)
  }
}

extension FITActivityEncoderTests {
  private func point(_ time: UInt32?, lon: Double? = 180, altitude: Double? = nil, speed: Double? = nil)
    -> FITTrackPoint
  {
    FITTrackPoint(
      lat: 0, lon: lon, altitudeMeters: altitude, heartRate: 120,
      speedMps: speed, distanceMeters: 20, timestamp: time)
  }

  private func lap(start: UInt32, points: [FITTrackPoint], timer: UInt32 = 2000) -> FITActivityLap {
    FITActivityLap(
      startTime: start, endTime: start + 2, elapsedMilliseconds: 2000,
      timerMilliseconds: timer, distanceMeters: 20, points: points)
  }

  @Test func writesMultisportSummaryAndPreservesTiming() throws {
    let sessions = [
      FITActivitySession(
        sport: .cycling,
        laps: [
          lap(start: 100, points: [point(100, altitude: 14_000)], timer: 1000),
          lap(start: 102, points: [point(104)]),
        ]),
      FITActivitySession(sport: .running, laps: [lap(start: 105, points: [point(106)])]),
    ]
    let bytes = try FITActivityEncoder.encode(sessions: sessions, localTimestamp: 3707)
    let summary = try FITActivityParser.parse(
      bytes: bytes, options: .init(validateFileCRC: true, validateHeaderCRC: true))
    #expect(summary.file.messages.first?.globalMessageNumber == FITGlobalMessage.fileID)
    #expect(summary.file.messages.first?.uint32Field(number: 4) == 100)
    #expect(summary.laps.count == 3)
    #expect(summary.points.first?.lon == -180)
    #expect(summary.points.first?.altitudeMeters == 14_000)
    #expect(summary.sessions.map { $0.uint16Field(number: FITSessionField.firstLapIndex) } == [0, 2])
    #expect(summary.sessions.map { $0.uint16Field(number: FITSessionField.numLaps) } == [2, 1])
    #expect(summary.sessions.map { $0.uint32Field(number: FITSessionField.totalElapsedTime) } == [4000, 2000])
    #expect(summary.sessions.map { $0.uint32Field(number: FITSessionField.totalTimerTime) } == [3000, 2000])
    #expect(summary.sport == nil)
    #expect(summary.sessionDistanceMeters == 60)
    let activity = try #require(summary.file.messages.last)
    #expect(activity.globalMessageNumber == FITGlobalMessage.activity)
    #expect(activity.uint16Field(number: FITActivityField.numSessions) == 2)
    #expect(activity.uint32Field(number: FITActivityField.totalTimerTime) == 5000)
    #expect(activity.uint32Field(number: FITActivityField.localTimestamp) == 3707)
  }

  @Test func rejectsUnrepresentableRecords() throws {
    let cases: [(FITTrackPoint, UInt8)] = [
      (point(nil), FITRecordField.timestamp), (point(99), FITRecordField.timestamp),
      (point(100, lon: .nan), FITRecordField.positionLong),
      (point(100, altitude: -501), FITRecordField.enhancedAltitude),
      (point(100, speed: .infinity), FITRecordField.enhancedSpeed),
      (point(100, speed: -1), FITRecordField.enhancedSpeed),
    ]
    for (point, field) in cases {
      let session = FITActivitySession(laps: [lap(start: 100, points: [point])])
      #expect(throws: FITWriterError.invalidRecordField(point: 0, number: field)) {
        try FITActivityEncoder.encode(sessions: [session])
      }
    }
  }

  @Test func preservesSubsecondDurationsAndAllowsGapsBetweenSessions() throws {
    var first = lap(start: 100, points: [point(100)])
    first.elapsedMilliseconds = 2250
    let sessions = [
      FITActivitySession(laps: [first, lap(start: 102, points: [point(103)])]),
      FITActivitySession(laps: [lap(start: 200, points: [point(200)])]),
    ]
    let summary = try FITActivityParser.parse(bytes: FITActivityEncoder.encode(sessions: sessions))
    #expect(summary.laps.map { $0.uint32Field(number: FITLapField.totalElapsedTime) } == [2250, 2000, 2000])
    #expect(summary.sessions.map { $0.uint32Field(number: FITSessionField.totalElapsedTime) } == [4250, 2000])
    #expect(summary.sessions.map { $0.uint32Field(number: FITSessionField.totalTimerTime) } == [4000, 2000])
    #expect(summary.file.messages.last?.uint32Field(number: FITActivityField.totalTimerTime) == 6000)
  }

  @Test func rejectsGapsBetweenLapsInOneSession() {
    let session = FITActivitySession(laps: [
      lap(start: 100, points: [point(100)]), lap(start: 162, points: [point(162)]),
    ])
    #expect(throws: FITWriterError.invalidLap(1)) { try FITActivityEncoder.encode(sessions: [session]) }
  }

  @Test(arguments: [UInt32(1000), 3000, 3_600_000])
  func rejectsLapElapsedTimeOutsideTimestampResolution(elapsed: UInt32) {
    var measured = lap(start: 100, points: [point(100)], timer: 1000)
    measured.elapsedMilliseconds = elapsed
    let session = FITActivitySession(laps: [measured])
    #expect(throws: FITWriterError.invalidLap(0)) { try FITActivityEncoder.encode(sessions: [session]) }
  }

  @Test func rejectsElapsedTimeDriftAcrossLaps() {
    var first = lap(start: 100, points: [point(100)])
    var second = lap(start: 102, points: [point(102)])
    first.elapsedMilliseconds = 2600
    second.elapsedMilliseconds = 2600
    let session = FITActivitySession(laps: [first, second])
    #expect(throws: FITWriterError.invalidSession(0)) { try FITActivityEncoder.encode(sessions: [session]) }
  }

  @Test func rejectsSessionElapsedTimeOverflow() {
    let first = FITActivityLap(
      startTime: 0, endTime: 3_000_000, elapsedMilliseconds: 3_000_000_000,
      timerMilliseconds: 2000, points: [point(0)])
    let second = FITActivityLap(
      startTime: 3_000_000, endTime: 6_000_000, elapsedMilliseconds: 3_000_000_000,
      timerMilliseconds: 2000, points: [])
    let session = FITActivitySession(laps: [first, second])
    #expect(throws: FITWriterError.invalidSession(0)) { try FITActivityEncoder.encode(sessions: [session]) }
  }
}
