import Foundation
import Vision
import UIKit
import ImageIO

/// On-device Vision classification / recognition to identify foods in a meal photo.
actor VisionFoodService {
    static let shared = VisionFoodService()

    struct VisionFoodResult: Sendable {
        var labels: [String]
        var confidenceTop: Double
    }

    /// Downsample on the worker actor and discard the original photo metadata.
    func journalPhoto(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.85)
    }

    func classifyFood(in imageData: Data) async throws -> VisionFoodResult {
        let request = VNClassifyImageRequest()
        request.revision = VNClassifyImageRequestRevision2
        try VNImageRequestHandler(data: imageData, options: [:]).perform([request])
        let observations = (request.results ?? []).filter { $0.confidence > 0.08 }.prefix(8)
        let labels = observations.map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        let preferred = labels.filter(Self.looksLikeFood)
        return VisionFoodResult(labels: preferred.isEmpty ? labels : preferred,
                                confidenceTop: Double(observations.first?.confidence ?? 0))
    }

    private static func looksLikeFood(_ label: String) -> Bool {
        let lower = label.lowercased()
        let keywords = [
            "food", "fruit", "vegetable", "meat", "bread", "pasta", "rice", "salad",
            "pizza", "soup", "sandwich", "burger", "cake", "dessert", "seafood",
            "chicken", "beef", "pork", "fish", "egg", "cheese", "noodle", "sushi",
            "apple", "banana", "berry", "tomato", "potato", "bean", "grain"
        ]
        return keywords.contains { lower.contains($0) }
    }
}

nonisolated enum VisionFoodError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .invalidImage: return "Could not read the meal photo."
        }
    }
}
