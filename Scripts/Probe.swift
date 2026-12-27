import Vision
import Metal
import CoreML
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
func label(_ device: MLComputeDevice) -> String {
    switch device {
    case .cpu: return "CPU"
    case .gpu(let gpu): return gpu.metalDevice.name
    case .neuralEngine(_): return "Neural Engine"
    @unknown default: return "Other"
    }
}
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
print("Memory", ProcessInfo.processInfo.physicalMemory / 1_073_741_824, "GiB")
print("Metal", MTLCreateSystemDefaultDevice()?.name ?? "unavailable")
print("Core ML", MLComputeDevice.allComputeDevices.map(label))
do {
    for (stage, devices) in try request.supportedComputeStageDevices {
        print("OCR", stage.rawValue, devices.map(label))
    }
} catch { print("Vision device information unavailable") }
#if canImport(FoundationModels)
if #available(macOS 26, *) {
    print("Apple on-device language model", SystemLanguageModel.default.availability)
}
#endif
