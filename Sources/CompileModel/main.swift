import CoreML
import Foundation

@main
struct CompileModel {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else {
            fputs("Usage: compile-model <input.mlpackage> <output.mlmodelc>\n", stderr)
            exit(2)
        }

        let inputURL = URL(fileURLWithPath: args[1]).standardizedFileURL
        let outputURL = URL(fileURLWithPath: args[2]).standardizedFileURL
        let fm = FileManager.default

        guard fm.fileExists(atPath: inputURL.path) else {
            fputs("Error: input not found at \(inputURL.path)\n", stderr)
            exit(1)
        }

        let compiledTempURL = try MLModel.compileModel(at: inputURL)
        defer {
            try? fm.removeItem(at: compiledTempURL)
        }

        try fm.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }
        try fm.copyItem(at: compiledTempURL, to: outputURL)
        print("Compiled \(inputURL.lastPathComponent) -> \(outputURL.path)")
    }
}
