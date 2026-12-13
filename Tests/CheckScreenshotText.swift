import Foundation
import Vision
import ImageIO

// Native screenshot acceptance probe; compile once and pass PNG, text and safe margin.
// OCR supplements visual inspection. It does not measure contrast or TV readability.
let arguments = CommandLine.arguments
guard (4...5).contains(arguments.count), let margin = Double(arguments[3]), margin >= 0,
      arguments.count == 4 || arguments[4] == "literal" else {
    print("Usage: CheckScreenshotText <png> <expected text> <bottom margin in pixels> [literal]")
    exit(2)
}
let url = URL(fileURLWithPath: arguments[1])
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("FAIL: cannot read screenshot")
    exit(2)
}
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.recognitionLanguages = ["pl-PL", "en-US"]
try VNImageRequestHandler(cgImage: image).perform([request])
func normalized(_ text: String) -> String {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
}
let literal = arguments.count == 5 && arguments[4] == "literal"
let expected = literal ? arguments[2] : normalized(arguments[2])
let observations = request.results ?? []
let lines = observations.compactMap { observation -> (String, Double)? in
    guard let text = observation.topCandidates(1).first?.string else { return nil }
    return (text, observation.boundingBox.minY * Double(image.height))
}
let readable = lines.filter { $0.1 >= margin }.map { literal ? $0.0 : normalized($0.0) }.joined()
let passed = readable.contains(expected)
for (text, bottom) in lines { print(String(format: "bottom=%.1f %@", bottom, text)) }
print(passed ? "PASS: complete text inside safe margin" : "FAIL: expected text missing, clipped or below safe margin")
exit(passed ? 0 : 1)
