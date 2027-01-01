// swift-tools-version:6.0
// BinderKit — 문서 묶음의 순서 규칙(화면·파일 접근 없음). 폴더 안 순서 파일의 형식도 여기서 정한다.
import PackageDescription

let package = Package(
    name: "BinderKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "BinderKit", targets: ["BinderKit"])],
    targets: [
        .target(name: "BinderKit"),
        .testTarget(name: "BinderKitTests", dependencies: ["BinderKit"]),
    ]
)
