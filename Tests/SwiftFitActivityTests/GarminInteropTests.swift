import Foundation
import SwiftFit
import SwiftFitActivity
import Testing

@Suite(.enabled(if: ProcessInfo.processInfo.environment["SWIFTFIT_INTEROP_DIR"] != nil))
struct GarminInteropTests {
  private struct Expected: Decodable {
    let name: String
    let types: [UInt16]
    let records: [[Int64?]]
  }

  @Test func matchesGarminSDK() throws {
    let path = try #require(ProcessInfo.processInfo.environment["SWIFTFIT_INTEROP_DIR"])
    let root = URL(fileURLWithPath: path)
    let manifest = try Data(contentsOf: root.appendingPathComponent("expected.json"))
    let options = FITDecodeOptions(validateFileCRC: true, validateHeaderCRC: true)
    for expected in try JSONDecoder().decode([Expected].self, from: manifest) {
      let bytes = try Data(contentsOf: root.appendingPathComponent(expected.name))
      let files = try FITFile.decodeChain(bytes: Array(bytes), options: options)
      let messages = files.flatMap(\.messages)
      let types = messages.map(\.globalMessageNumber)
      #expect(types.elementsEqual(expected.types), "message sequence: \(expected.name)")
      let records = messages.filter { $0.globalMessageNumber == FITGlobalMessage.record }
      #expect(records.count == expected.records.count)
      for (index, pair) in zip(records, expected.records).enumerated() {
        let (record, reference) = pair
        let values = [
          record.uint32Field(number: 253).map(Int64.init),
          record.sint32Field(number: 0).map(Int64.init),
          record.sint32Field(number: 1).map(Int64.init),
          record.uint8Field(number: 3).map(Int64.init),
          record.uint32Field(number: 5).map(Int64.init),
          record.uint16Field(number: 2).map(Int64.init),
          record.uint32Field(number: 73).map(Int64.init),
        ]
        if values != reference {
          Issue.record("Record \(index) in \(expected.name): \(values) versus Garmin \(reference)")
          break
        }
      }
      if expected.name == "Activity.fit" {
        let file = try #require(files.first)
        #expect(file.developerDataIDs[0]?.applicationId == [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15])
        let key = DeveloperFieldKey(developerDataIndex: 0, fieldDefinitionNumber: 1)
        #expect(file.developerFieldDefinitions[key]?.units == "bpm")
        #expect(records.first?.developerField(number: 1, developerDataIndex: 0)?.values == [.uint8(126)])
      }
      if expected.name == "activity_multisport.fit" {
        let summary = FITActivityParser.parse(try #require(files.first))
        #expect(summary.sessions.map { $0.enumField(number: 5) } == [2, 1])
        #expect(summary.laps.count == 7)
        #expect(summary.sport == nil)
      }
    }
    let truncated = try Data(contentsOf: root.appendingPathComponent("truncated.fit"))
    #expect(throws: FITError.truncated) { try FITFile(data: truncated) }

    let start: UInt32 = 1_000_000_030
    let points = (0..<10).map { index in
      FITTrackPoint(
        lat: nil, lon: nil, altitudeMeters: nil, heartRate: UInt8(130 + index),
        speedMps: nil, distanceMeters: Double(index), timestamp: start + UInt32(index))
    }
    let lap = FITActivityLap(
      startTime: start, endTime: start + 9, elapsedMilliseconds: 9000,
      timerMilliseconds: 9000, distanceMeters: 9, points: points)
    let session = FITActivitySession(sport: .running, laps: [lap])
    for compressed in [false, true] {
      let bytes = try FITActivityEncoder.encode(
        sessions: [session], localTimestamp: start + 3609,
        useCompressedTimestamps: compressed)
      let name = compressed ? "compressed.fit" : "normal.fit"
      try Data(bytes).write(to: root.appendingPathComponent(name))
    }
  }
}
