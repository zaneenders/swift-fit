import SwiftFit
import SwiftFitActivity

func roundTrip() -> Bool {
  let start: UInt32 = 1_000_000_025
  let points = (0..<12).map { i in
    FITTrackPoint(
      lat: 45, lon: 180, altitudeMeters: 800, heartRate: 123,
      speedMps: 5, distanceMeters: Double(i), timestamp: start + UInt32(i))
  }
  let lap = FITActivityLap(
    startTime: start, endTime: start + 11, elapsedMilliseconds: 11_000,
    timerMilliseconds: 11_000, points: points)
  guard
    let bytes = try? FITActivityEncoder.encode(
      sessions: [.init(sport: .running, laps: [lap])],
      useCompressedTimestamps: true),
    let summary = try? FITActivityParser.parse(
      bytes: bytes, options: .init(validateFileCRC: true, validateHeaderCRC: true))
  else { return false }
  return summary.points.count == 12 && summary.points.last?.timestamp == start + 11
    && summary.points.first?.lon == -180 && summary.sessions.count == 1
}

precondition(roundTrip())

func roundTripFieldName() -> Bool {
  var writer = FITWriter()
  let name = " vélo 🎿 "
  do {
    let description = try writer.define(
      globalMessageNumber: FITGlobalMessage.fieldDescription,
      fields: [(0, 1, .uint8), (1, 1, .uint8), (2, 1, .uint8), (3, name.utf8.count + 1, .string)])
    try writer.write(localType: description, values: [.uint8(0), .uint8(0), .uint8(2), .string(name)])
    let bytes = try writer.finish()
    let file = try FITFile(span: bytes.span, options: .init(validateFileCRC: true))
    let key = DeveloperFieldKey(developerDataIndex: 0, fieldDefinitionNumber: 0)
    return file.developerFieldDefinitions[key]?.fieldName.utf8.elementsEqual(name.utf8) == true
  } catch {
    return false
  }
}

precondition(roundTripFieldName())
