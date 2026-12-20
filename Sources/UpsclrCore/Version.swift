import Foundation
import UniformTypeIdentifiers

public enum UpsclrInfo {
    public static let appName = "Upsclr"
    public static let cliName = "upsclr"
    public static let version = "1.0.0" // x-release-please-version
    public static let bundleIdentifier = "com.gridness.upsclr"

    public static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tif", "tiff", "bmp", "gif",
    ]

    public static let supportedInputTypes: [UTType] = [
        .png, .jpeg, .heic, .tiff, .webP, .bmp, .gif, .image,
    ]
}
