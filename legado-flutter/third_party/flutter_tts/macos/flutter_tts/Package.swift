// swift-tools-version: 5.9
// Swift Package Manager manifest for the vendored flutter_tts macOS implementation.
// Flutter discovers plugins via macos/<plugin_name>/Package.swift and expects the
// library product to be the hyphenated plugin name (flutter_tts -> flutter-tts).

import PackageDescription

let package = Package(
  name: "flutter_tts",
  platforms: [
    .macOS("12.0"),
  ],
  products: [
    .library(name: "flutter-tts", targets: ["flutter_tts"]),
  ],
  dependencies: [],
  targets: [
    .target(
      name: "flutter_tts",
      dependencies: []
    ),
  ]
)
