import Foundation
import UniformTypeIdentifiers

public enum UpsclrInfo {
    public static let appName = "Upsclr"
    public static let cliName = "upsclr"
    public static let version = "1.1.0" // x-release-please-version
    public static let bundleIdentifier = "com.gridness.upsclr"

    public static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tif", "tiff", "bmp", "gif",
    ]

    public static let supportedVideoExtensions: Set<String> = [
        "mp4", "mov", "m4v",
    ]

    public static let allSupportedExtensions: Set<String> = supportedExtensions.union(supportedVideoExtensions)

    public static let supportedInputTypes: [UTType] = [
        .png, .jpeg, .heic, .tiff, .webP, .bmp, .gif, .image,
    ]

    public static let supportedVideoInputTypes: [UTType] = [
        .mpeg4Movie, .quickTimeMovie, .appleProtectedMPEG4Video, .movie,
    ]

    public static let supportedImageUTTypeIdentifiers: [String] = [
        "public.png",
        "public.jpeg",
        "org.webmproject.webp",
        "public.heic",
        "public.heif",
        "public.tiff",
        "com.microsoft.bmp",
        "com.compuserve.gif",
    ]

    public static let supportedVideoUTTypeIdentifiers: [String] = [
        "public.mpeg-4",
        "com.apple.quicktime-movie",
        "com.apple.m4v-video",
    ]

    public static let allSupportedUTTypeIdentifiers: [String] =
        supportedImageUTTypeIdentifiers + supportedVideoUTTypeIdentifiers

    public static let allSupportedInputTypes: [UTType] = supportedInputTypes + supportedVideoInputTypes

    public static func isImageURL(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isVideoURL(_ url: URL) -> Bool {
        supportedVideoExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isSupportedMediaURL(_ url: URL) -> Bool {
        allSupportedExtensions.contains(url.pathExtension.lowercased())
    }
}
