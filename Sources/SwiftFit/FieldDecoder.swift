/// The definition supplies the field boundary. Some devices declare a wider base
/// type than the actual payload. Keep every byte of those fields in wire order.
func decodeField(_ bytes: borrowing Span<UInt8>, baseType: BaseType, bigEndian: Bool) -> [Value] {
  guard !bytes.isEmpty, baseType != .invalid else { return [.invalid] }
  if baseType == .string { return decodeFITStrings(bytes) }
  let width = baseType.size
  if !bytes.count.isMultiple(of: width) {
    return bytes.indices.map { .byte(bytes[$0]) }
  }
  if baseType == .byte {
    guard bytes.indices.contains(where: { bytes[$0] != 0xFF }) else { return [.invalid] }
    return bytes.indices.map { .byte(bytes[$0]) }
  }

  let payload = RawSpan(elements: copy bytes)
  var values: [Value] = []
  values.reserveCapacity(bytes.count / width)
  for offset in stride(from: 0, to: bytes.count, by: width) {
    let raw: UInt64
    switch width {
    case 1: raw = UInt64(bytes[offset])
    case 2:
      let bits = payload.load(fromByteOffset: offset, as: UInt16.self)
      raw = UInt64(bigEndian ? bits.bigEndian : bits.littleEndian)
    case 4:
      let bits = payload.load(fromByteOffset: offset, as: UInt32.self)
      raw = UInt64(bigEndian ? bits.bigEndian : bits.littleEndian)
    default:
      let bits = payload.load(fromByteOffset: offset, as: UInt64.self)
      raw = bigEndian ? bits.bigEndian : bits.littleEndian
    }
    if raw == baseType.invalidValue {
      values.append(.invalid)
      continue
    }
    switch baseType {
    case .enumType: values.append(.enumType(UInt8(raw)))
    case .sint8: values.append(.sint8(Int8(bitPattern: UInt8(raw))))
    case .uint8: values.append(.uint8(UInt8(raw)))
    case .uint8z: values.append(.uint8z(UInt8(raw)))
    case .sint16: values.append(.sint16(Int16(bitPattern: UInt16(raw))))
    case .uint16: values.append(.uint16(UInt16(raw)))
    case .uint16z: values.append(.uint16z(UInt16(raw)))
    case .sint32: values.append(.sint32(Int32(bitPattern: UInt32(raw))))
    case .uint32: values.append(.uint32(UInt32(raw)))
    case .uint32z: values.append(.uint32z(UInt32(raw)))
    case .float32: values.append(.float32(Float(bitPattern: UInt32(raw))))
    case .float64: values.append(.float64(Double(bitPattern: raw)))
    case .sint64: values.append(.sint64(Int64(bitPattern: raw)))
    case .uint64: values.append(.uint64(raw))
    case .uint64z: values.append(.uint64z(raw))
    case .byte, .string, .invalid: preconditionFailure("handled before numeric decoding")
    }
  }
  return values
}

/// Preserve leading empty strings and discard trailing null padding.
private func decodeFITStrings(_ bytes: borrowing Span<UInt8>) -> [Value] {
  var end = bytes.count
  while end > 0 && bytes[end - 1] == 0 { end -= 1 }
  var values: [Value] = []
  var start = 0
  while start < end {
    var stop = start
    while stop < end && bytes[stop] != 0 { stop += 1 }
    let text = bytes.extracting(start..<stop).withUnsafeBufferPointer {
      // String copies and repairs the UTF-8 while the span's storage is borrowed.
      unsafe String(decoding: $0, as: UTF8.self)
    }
    values.append(.string(text))
    start = stop + 1
  }
  return values
}
