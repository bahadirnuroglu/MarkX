import Foundation
import ImageIO
import Vision

/// On-device reading of an image: the text in it (OCR) and what it appears to show.
enum ImageAnalyzer {
    static func analyze(_ url: URL) -> (text: String, labels: String) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return ("", "") }

        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        let supported = (try? textRequest.supportedRecognitionLanguages()) ?? []
        let wanted = ["tr-TR", "en-US"].filter(supported.contains)
        if wanted.count == 2 { textRequest.recognitionLanguages = wanted }
        else { textRequest.automaticallyDetectsLanguage = true }

        let classifyRequest = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: image).perform([textRequest, classifyRequest])

        let text = (textRequest.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
        let labels = (classifyRequest.results ?? [])
            .filter { $0.confidence > 0.3 }
            .prefix(8)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
            .joined(separator: ", ")
        return (String(text.prefix(4000)), labels)
    }
}
