// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AppCleaner",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "AppCleaner", targets: ["AppCleaner"])],
    targets: [.executableTarget(name: "AppCleaner")]
)
