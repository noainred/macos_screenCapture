import CoreGraphics
import Foundation
import Vision

/// Vision 프레임워크 기반 텍스트 인식(OCR) 서비스.
enum OCRService {
    /// Vision 텍스트 인식 (한국어+영어, .accurate). 인식된 줄을 위→아래, 왼→오른쪽 순서로 개행 결합.
    /// 인식 결과가 없으면 빈 문자열.
    static func recognizeText(in image: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["ko-KR", "en-US"]
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    // Vision 의 boundingBox 는 좌하단 원점 정규화 좌표.
                    // minY 가 클수록 화면에서 더 위쪽 → 내림차순 정렬이 위→아래 순서.
                    // 거의 같은 줄(높이 차 1% 이내)은 왼→오른쪽(minX 오름차순)으로 정렬.
                    let sorted = observations.sorted { a, b in
                        if abs(a.boundingBox.minY - b.boundingBox.minY) > 0.01 {
                            return a.boundingBox.minY > b.boundingBox.minY
                        }
                        return a.boundingBox.minX < b.boundingBox.minX
                    }
                    let lines = sorted.compactMap { $0.topCandidates(1).first?.string }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
