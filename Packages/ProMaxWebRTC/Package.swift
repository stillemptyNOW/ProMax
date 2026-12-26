// swift-tools-version: 5.9
import PackageDescription

// The upstream M144 manifest declares visionOS 26 with tools 5.9, which cannot
// be evaluated by SwiftPM. Retain the upstream release artifact and SHA-256 but
// describe only the platform used by ProMax. The immutable source is:
// https://github.com/webrtc-sdk/Specs/blob/29b7a1bcfad4482d938d4b9726aecd4af11dbf20/Package.swift
let package = Package(
    name: "WebRTC",
    platforms: [.iOS(.v13)],
    products: [.library(name: "WebRTC", targets: ["WebRTC"])],
    targets: [
        .binaryTarget(
            name: "WebRTC",
            url: "https://github.com/webrtc-sdk/Specs/releases/download/144.7559.09/WebRTC.xcframework.zip",
            checksum: "8edb3c20a3f5cef76bfc77ec79d749f3a4ae644d099e466972fcd7312d32a854"
        )
    ]
)
