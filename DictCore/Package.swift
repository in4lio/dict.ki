// swift-tools-version: 6.1
import PackageDescription

let mlx: [Target.Dependency] = [
    .product(name: "MLX", package: "mlx-swift"),
    .product(name: "MLXLLM", package: "mlx-swift-lm"),
    .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
    .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
    .product(name: "MLXFoundationModels", package: "mlx-swift-lm"),
    .product(name: "HuggingFace", package: "swift-huggingface"),
    .product(name: "Tokenizers", package: "swift-transformers"),
]

let package = Package(
    name: "DictCore",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [
        .library(name: "DictCore", targets: ["DictCore"]),
        .executable(name: "modelsmoke", targets: ["modelsmoke"]),
        .executable(name: "dicteval", targets: ["dicteval"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMinor(from: "0.33.0")),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.33.0")),
        .package(url: "https://github.com/huggingface/swift-huggingface", from: "0.9.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.0"),
    ],
    targets: [
        .target(name: "DictCore", dependencies: mlx, swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "modelsmoke", dependencies: mlx, swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "dicteval", dependencies: ["DictCore", .product(name: "HuggingFace", package: "swift-huggingface")],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
