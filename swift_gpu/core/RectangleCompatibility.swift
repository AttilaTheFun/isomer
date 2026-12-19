// Keep the legacy SwiftGPU API while the implementation lives in one module.
import IsomerRectangleGeometry

public let gpuRectInstanceStride = IsomerRectangleGeometry.gpuRectInstanceStride

public func expandRectInstances(_ instances: [Float]) -> [Float] {
    IsomerRectangleGeometry.expandRectInstances(instances)
}
