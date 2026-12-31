import Foundation
import CoreML

/// Minimal C ABI wrapper around the pinned streaming DF3 graph.
/// Core ML owns inference; Rust owns audio, normalization and overlap-add.
private final class CoreMLDenoiser {
    private enum Failure: Error { case missingModel, badTensor(String) }
    private let model: MLModel
    private let erb: MLMultiArray
    private let spec: MLMultiArray
    private let states: [MLMultiArray]
    private let provider: MLDictionaryFeatureProvider
    private static let stateInputs = ["h_enc_in", "h_erb_in", "h_df_in"]
    private static let stateOutputs = ["h_enc_out", "h_erb_out", "h_df_out"]

    // Swift's static initialization is synchronized. Reuse the compiled package on
    // fallback / enable toggles instead of repeatedly compiling on the loader thread.
    private static let compiledModelURL: Result<URL, Error> = Result {
        let url: URL
        if let compiled = Bundle.main.url(forResource: "DeepFilterNet3-Streaming", withExtension: "mlmodelc") {
            url = compiled
        } else if let package = Bundle.main.url(forResource: "DeepFilterNet3-Streaming", withExtension: "mlpackage") {
            // Linux cannot run Apple's coremlcompiler. Compile on the device's loader thread.
            url = try MLModel.compileModel(at: package)
        } else {
            throw Failure.missingModel
        }
        return url
    }

    init(cpuOnly: Bool) throws {
        let url = try Self.compiledModelURL.get()
        let config = MLModelConfiguration()
        config.computeUnits = cpuOnly ? .cpuOnly : .cpuAndNeuralEngine
        model = try MLModel(contentsOf: url, configuration: config)

        func tensor(_ name: String, _ shape: [Int], description: MLModelDescription) throws -> MLMultiArray {
            guard let constraint = description.inputDescriptionsByName[name]?.multiArrayConstraint,
                  constraint.shape.map({ $0.intValue }) == shape,
                  constraint.dataType == .float16 || constraint.dataType == .float32 else {
                throw Failure.badTensor(name)
            }
            return try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: constraint.dataType)
        }
        let desc = model.modelDescription
        erb = try tensor("feat_erb_buf", [1, 1, 10, 32], description: desc)
        spec = try tensor("feat_spec_buf", [1, 2, 10, 96], description: desc)
        states = try [
            tensor("h_enc_in", [1, 1, 256], description: desc),
            tensor("h_erb_in", [2, 1, 256], description: desc),
            tensor("h_df_in", [2, 1, 256], description: desc)
        ]
        var inputs: [String: MLFeatureValue] = [
            "feat_erb_buf": MLFeatureValue(multiArray: erb),
            "feat_spec_buf": MLFeatureValue(multiArray: spec)
        ]
        for (name, state) in zip(Self.stateInputs, states) {
            inputs[name] = MLFeatureValue(multiArray: state)
        }
        provider = try MLDictionaryFeatureProvider(dictionary: inputs)
        reset()
    }

    // Core ML outputs can be non-contiguous: preserve logical tensor ordering.
    private struct Access {
        let pointer: UnsafeMutableRawPointer
        let type: MLMultiArrayDataType
        let shape: [Int]
        let strides: [Int]
        let contiguous: Bool
        init(_ a: MLMultiArray) {
            pointer = a.dataPointer
            type = a.dataType
            shape = a.shape.map { $0.intValue }
            strides = a.strides.map { $0.intValue }
            var expected = 1
            var packed = true
            for dim in shape.indices.reversed() {
                if shape[dim] > 1 && strides[dim] != expected { packed = false }
                expected *= shape[dim]
            }
            contiguous = packed
        }
        func offset(_ index: Int) -> Int {
            if contiguous { return index }
            var i = index
            var result = 0
            for dim in shape.indices.reversed() {
                result += (i % shape[dim]) * strides[dim]
                i /= shape[dim]
            }
            return result
        }
        func get(_ index: Int) -> Float {
            let pos = offset(index)
            if type == .float16 { return Float(pointer.assumingMemoryBound(to: Float16.self)[pos]) }
            return pointer.assumingMemoryBound(to: Float.self)[pos]
        }
        func set(_ index: Int, _ value: Float) {
            let pos = offset(index)
            if type == .float16 { pointer.assumingMemoryBound(to: Float16.self)[pos] = Float16(value) }
            else { pointer.assumingMemoryBound(to: Float.self)[pos] = value }
        }
    }

    func reset() {
        for array in states {
            let access = Access(array)
            for i in 0..<array.count { access.set(i, 0) }
        }
    }

    private func output(_ prediction: MLFeatureProvider, _ name: String, _ count: Int) throws -> MLMultiArray {
        guard let a = prediction.featureValue(for: name)?.multiArrayValue,
              a.count == count, a.dataType == .float16 || a.dataType == .float32 else {
            throw Failure.badTensor(name)
        }
        return a
    }

    func process(erbInput: UnsafePointer<Float>, specInput: UnsafePointer<Float>,
                 mask: UnsafeMutablePointer<Float>, coefs: UnsafeMutablePointer<Float>,
                 lsnr: UnsafeMutablePointer<Float>) throws {
        let a = Access(erb), b = Access(spec)
        for i in 0..<erb.count { a.set(i, erbInput[i]) }
        for i in 0..<spec.count { b.set(i, specInput[i]) }
        let result = try model.prediction(from: provider)
        let m = try output(result, "erb_mask", 32)
        let c = try output(result, "df_coefs", 960)
        let snr = try output(result, "lsnr", 1)
        lsnr.pointee = Access(snr).get(0)
        let ma = Access(m), ca = Access(c)
        for i in 0..<m.count { mask[i] = ma.get(i) }
        for i in 0..<c.count { coefs[i] = ca.get(i) }
        for (name, state) in zip(Self.stateOutputs, states) {
            let next = try output(result, name, state.count)
            let from = Access(next), to = Access(state)
            for i in 0..<state.count {
                let value = from.get(i)
                guard value.isFinite else { throw Failure.badTensor(name) }
                to.set(i, value)
            }
        }
    }
}

@_cdecl("flspeak_df3_coreml_create")
public func flspeakDF3CoreMLCreate(_ cpuOnly: Int32) -> UnsafeMutableRawPointer? {
    autoreleasepool {
        do {
            let engine = try CoreMLDenoiser(cpuOnly: cpuOnly != 0)
            NSLog("FlSpeak DF3 Core ML loaded: %@", cpuOnly != 0 ? "CPU-only" : "CPU + Neural Engine")
            return Unmanaged.passRetained(engine).toOpaque()
        } catch {
            NSLog("FlSpeak DF3 Core ML initialization failed: %@", String(describing: error))
            return nil
        }
    }
}

@_cdecl("flspeak_df3_coreml_destroy")
public func flspeakDF3CoreMLDestroy(_ handle: UnsafeMutableRawPointer?) {
    if let handle { Unmanaged<CoreMLDenoiser>.fromOpaque(handle).release() }
}

@_cdecl("flspeak_df3_coreml_reset")
public func flspeakDF3CoreMLReset(_ handle: UnsafeMutableRawPointer?) {
    if let handle { Unmanaged<CoreMLDenoiser>.fromOpaque(handle).takeUnretainedValue().reset() }
}

@_cdecl("flspeak_df3_coreml_process")
public func flspeakDF3CoreMLProcess(_ handle: UnsafeMutableRawPointer?,
                                    _ erb: UnsafePointer<Float>?, _ spec: UnsafePointer<Float>?,
                                    _ mask: UnsafeMutablePointer<Float>?, _ coefs: UnsafeMutablePointer<Float>?,
                                    _ lsnr: UnsafeMutablePointer<Float>?) -> Int32 {
    guard let handle, let erb, let spec, let mask, let coefs, let lsnr else { return -1 }
    return autoreleasepool {
        do {
            try Unmanaged<CoreMLDenoiser>.fromOpaque(handle).takeUnretainedValue()
                .process(erbInput: erb, specInput: spec, mask: mask, coefs: coefs, lsnr: lsnr)
            return 0
        } catch {
            NSLog("FlSpeak DF3 Core ML prediction failed: %@", String(describing: error))
            return -2
        }
    }
}
