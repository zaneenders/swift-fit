// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "WasmSmoke",
  dependencies: [.package(name: "SwiftFitPackage", path: "../..")],
  targets: [
    .executableTarget(name: "WasmSmoke", dependencies: [
      .product(name: "SwiftFit", package: "SwiftFitPackage"),
      .product(name: "SwiftFitActivity", package: "SwiftFitPackage"),
    ])
  ]
)
