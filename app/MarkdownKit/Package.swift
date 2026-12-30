// swift-tools-version:6.0
// MarkdownKit: 마크다운 글을 읽고, 화면용 HTML로 바꾸고, 다시 쓰는 부분. 화면(AppKit)도 HWP 코어도 모른다.
import PackageDescription

let package = Package(
    name: "MarkdownKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MarkdownKit", targets: ["MarkdownKit"])],
    targets: [
        .target(name: "MarkdownKit"),
        .testTarget(name: "MarkdownKitTests", dependencies: ["MarkdownKit"]),
    ]
)
