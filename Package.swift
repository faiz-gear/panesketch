// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "PaneSketch",
  defaultLocalization: "en",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "PaneSketchDomain", targets: ["PaneSketchDomain"]),
    .library(name: "PaneSketchApplication", targets: ["PaneSketchApplication"]),
    .library(name: "PaneSketchInfrastructure", targets: ["PaneSketchInfrastructure"]),
    .library(name: "PaneSketchPresentation", targets: ["PaneSketchPresentation"]),
    .library(name: "PaneSketchE2EHarness", targets: ["PaneSketchE2EHarness"]),
    .executable(name: "PaneSketchDesktop", targets: ["PaneSketchApp"]),
    .executable(name: "PaneSketchCLI", targets: ["PaneSketchCLI"]),
    .executable(name: "PaneSketchWindowTestHost", targets: ["WindowTestHost"]),
  ],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0")
  ],
  targets: [
    .target(name: "PaneSketchDomain"),
    .target(name: "PaneSketchApplication", dependencies: ["PaneSketchDomain"]),
    .target(
      name: "PaneSketchInfrastructure",
      dependencies: ["PaneSketchApplication", "PaneSketchDomain"]
    ),
    .target(
      name: "PaneSketchUpdateInfrastructure",
      dependencies: [
        "PaneSketchApplication",
        .product(name: "Sparkle", package: "Sparkle"),
      ]
    ),
    .target(
      name: "PaneSketchPresentation",
      dependencies: ["PaneSketchApplication", "PaneSketchDomain"],
      resources: [.process("Resources")]
    ),
    .executableTarget(
      name: "PaneSketchApp",
      dependencies: [
        "PaneSketchApplication", "PaneSketchDomain", "PaneSketchInfrastructure",
        "PaneSketchPresentation", "PaneSketchUpdateInfrastructure",
      ],
      resources: [.process("Resources")],
      linkerSettings: [
        .unsafeFlags(
          ["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"],
          .when(platforms: [.macOS]))
      ]
    ),
    .executableTarget(
      name: "PaneSketchCLI",
      dependencies: ["PaneSketchApplication", "PaneSketchDomain", "PaneSketchInfrastructure"],
      resources: [.process("Resources")]
    ),
    .executableTarget(name: "WindowTestHost", dependencies: ["PaneSketchE2EHarness"]),
    .target(name: "PaneSketchE2EHarness"),
    .executableTarget(
      name: "PaneSketchMutationLockProbe",
      dependencies: ["PaneSketchInfrastructure"]
    ),
    .testTarget(name: "PaneSketchDomainTests", dependencies: ["PaneSketchDomain"]),
    .testTarget(
      name: "PaneSketchApplicationTests",
      dependencies: ["PaneSketchApplication", "PaneSketchDomain"]),
    .testTarget(
      name: "PaneSketchIntegrationTests",
      dependencies: ["PaneSketchApplication", "PaneSketchDomain", "PaneSketchInfrastructure"]
    ),
    .testTarget(
      name: "PaneSketchPresentationTests",
      dependencies: [
        "PaneSketchApplication", "PaneSketchDomain", "PaneSketchPresentation",
        "PaneSketchInfrastructure",
      ]
    ),
    .testTarget(
      name: "PaneSketchE2EHarnessTests", dependencies: ["PaneSketchE2EHarness"]),
    .testTarget(
      name: "PaneSketchCLITests",
      dependencies: [
        "PaneSketchCLI", "PaneSketchApplication", "PaneSketchDomain", "PaneSketchInfrastructure",
      ]
    ),
    .testTarget(
      name: "PaneSketchAppTests",
      dependencies: ["PaneSketchApp", "PaneSketchDomain", "PaneSketchInfrastructure"]
    ),
    .testTarget(
      name: "PaneSketchUpdateInfrastructureTests",
      dependencies: ["PaneSketchUpdateInfrastructure"]
    ),
  ],
  swiftLanguageModes: [.v6]
)
