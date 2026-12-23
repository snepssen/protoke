import Foundation
import MLX

public struct MLXModelError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The parts of the model's `config.json` that decide its shape.
struct ParakeetConfig: Decodable {
    struct Preprocessor: Decodable {
        let sample_rate: Int, features: Int, n_fft: Int
        let window_size: Double, window_stride: Double
        let window: String, normalize: String
    }
    struct Encoder: Decodable {
        let n_layers: Int, d_model: Int, n_heads: Int, subsampling_factor: Int, conv_kernel_size: Int
        let self_attention_model: String, subsampling: String
        let use_bias: Bool?, xscaling: Bool?, causal_downsampling: Bool?
    }
    struct Decoder: Decodable {
        struct Network: Decodable { let pred_hidden: Int, pred_rnn_layers: Int }
        let prednet: Network
    }
    struct Joint: Decodable {
        struct Network: Decodable { let activation: String }
        let vocabulary: [String]
        let jointnet: Network
    }
    struct Decoding: Decodable {
        struct Greedy: Decodable { let max_symbols: Int? }
        let model_type: String, durations: [Int]
        let greedy: Greedy?
    }
    let preprocessor: Preprocessor, encoder: Encoder, decoder: Decoder, joint: Joint, decoding: Decoding

    /// Refuses a model this code would run wrongly.
    func check() throws {
        let p = preprocessor, e = encoder
        let known = decoding.model_type == "tdt" && !decoding.durations.isEmpty && decoding.durations.allSatisfy { $0 >= 0 }
            && p.sample_rate == 16_000 && p.n_fft == 512 && p.window_size == 0.025 && p.window_stride == 0.01
            && ["hann", "hanning"].contains(p.window) && p.normalize == "per_feature"
            && e.self_attention_model == "rel_pos" && e.subsampling == "dw_striding" && e.subsampling_factor == 8
            && e.conv_kernel_size % 2 == 1 && e.xscaling != true && e.causal_downsampling != true
            && e.n_heads > 0 && e.d_model % e.n_heads == 0 && joint.jointnet.activation == "relu"
        guard known else { throw MLXModelError("This speech model is of a kind Protoke cannot run.") }
    }
}

/// Parakeet TDT's encoder, predictor and joint network, one sound at a time.
struct ParakeetNetwork {
    typealias State = [(hidden: MLXArray, cell: MLXArray)]

    private let weights: [String: MLXArray]
    private let config: ParakeetConfig

    init(weights file: URL, config: ParakeetConfig) throws {
        self.config = config
        weights = try loadArrays(url: file).mapValues { $0.asType(.bfloat16) }
        for name in ["encoder.pre_encode.out.weight", "encoder.layers.\(config.encoder.n_layers - 1).norm_out.weight",
                     "decoder.prediction.embed.weight", "decoder.prediction.dec_rnn.lstm.\(config.decoder.prednet.pred_rnn_layers - 1).Wx",
                     "joint.joint_net.2.weight"] where weights[name] == nil {
            throw MLXModelError("The speech model is incomplete: \(name) is missing.")
        }
        // A few at a time: the file holds single precision, twice what is kept.
        for name in weights.keys.sorted() { weights[name]?.eval() }
        Memory.clearCache()
    }

    private func weight(_ name: String) -> MLXArray {
        guard let value = weights[name] else { fatalError("The speech model has no \(name).") }
        return value
    }

    private func linear(_ x: MLXArray, _ name: String) -> MLXArray {
        let matrix = weight(name + ".weight").T
        return weights[name + ".bias"].map { addMM($0, x, matrix) } ?? matmul(x, matrix)
    }

    private func norm(_ x: MLXArray, _ name: String) -> MLXArray {
        MLXFast.layerNorm(x, weight: weight(name + ".weight"), bias: weights[name + ".bias"], eps: 1e-5)
    }

    // MARK: Encoder

    /// `[1, frames, bins]` to `[1, steps, width]`, a step for every eight frames.
    func encode(_ features: MLXArray) -> MLXArray {
        var x = subsample(features)
        let places = positions(x.dim(1)).asType(x.dtype)
        for layer in 0..<config.encoder.n_layers {
            let name = "encoder.layers.\(layer)"
            x = x + 0.5 * feedForward(norm(x, name + ".norm_feed_forward1"), name + ".feed_forward1")
            x = x + attention(norm(x, name + ".norm_self_att"), places, name + ".self_attn")
            x = x + convolution(norm(x, name + ".norm_conv"), name + ".conv")
            x = x + 0.5 * feedForward(norm(x, name + ".norm_feed_forward2"), name + ".feed_forward2")
            x = norm(x, name + ".norm_out")
        }
        return x
    }

    private func subsample(_ features: MLXArray) -> MLXArray {
        func layer(_ x: MLXArray, _ index: Int, stride: Int, padding: Int, groups: Int) -> MLXArray {
            let name = "encoder.pre_encode.conv.\(index)"
            return conv2d(x, weight(name + ".weight"), stride: .init(stride), padding: .init(padding), groups: groups) + weight(name + ".bias")
        }
        var x = features.expandedDimensions(axis: 3)
        x = maximum(layer(x, 0, stride: 2, padding: 1, groups: 1), Float(0))
        for index in [2, 5] {
            x = layer(x, index, stride: 2, padding: 1, groups: x.dim(3))
            x = maximum(layer(x, index + 1, stride: 1, padding: 0, groups: 1), Float(0))
        }
        // [1, time, bins, channels] to one row of channels by bins per step.
        x = x.transposed(0, 1, 3, 2)
        return linear(x.reshaped(1, x.dim(1), -1), "encoder.pre_encode.out")
    }

    /// Sines and cosines of the distance between two steps, farthest ahead first.
    private func positions(_ steps: Int) -> MLXArray {
        let width = config.encoder.d_model
        let distance = MLXArray((-(steps - 1)...(steps - 1)).reversed().map(Float.init)).expandedDimensions(axis: 1)
        let rate = exp(MLXArray(stride(from: 0, to: width, by: 2).map(Float.init)) * Float(-(Foundation.log(10_000.0) / Double(width))))
        let angle = distance * rate
        return stacked([sin(angle), cos(angle)], axis: -1).reshaped(1, 2 * steps - 1, width)
    }

    private func feedForward(_ x: MLXArray, _ name: String) -> MLXArray {
        linear(silu(linear(x, name + ".linear1")), name + ".linear2")
    }

    private func silu(_ x: MLXArray) -> MLXArray { x * sigmoid(x) }

    private func attention(_ x: MLXArray, _ positions: MLXArray, _ name: String) -> MLXArray {
        let heads = config.encoder.n_heads, width = config.encoder.d_model / heads, steps = x.dim(1)
        let scale = Float(pow(Double(width), -0.5))
        func split(_ x: MLXArray) -> MLXArray { x.reshaped(1, x.dim(1), heads, width) }
        let q = split(linear(x, name + ".linear_q"))
        let k = split(linear(x, name + ".linear_k")).transposed(0, 2, 1, 3)
        let v = split(linear(x, name + ".linear_v")).transposed(0, 2, 1, 3)
        let p = split(linear(positions, name + ".linear_pos")).transposed(0, 2, 1, 3)
        let content = (q + weight(name + ".pos_bias_u")).transposed(0, 2, 1, 3)
        let place = (q + weight(name + ".pos_bias_v")).transposed(0, 2, 1, 3)

        // Shift every row along by one, so a column is a step instead of a distance.
        var bias = matmul(place, p.swappedAxes(-2, -1))
        let distances = bias.dim(3)
        bias = padded(bias, widths: [0, 0, 0, [1, 0]]).reshaped(1, heads, distances + 1, steps)
        bias = bias[0..., 0..., 1...].reshaped(1, heads, steps, distances)[.ellipsis, ..<steps] * scale
        let heard = MLXFast.scaledDotProductAttention(queries: content, keys: k, values: v, scale: scale, mask: bias)
        return linear(heard.transposed(0, 2, 1, 3).reshaped(1, steps, -1), name + ".linear_out")
    }

    private func convolution(_ x: MLXArray, _ name: String) -> MLXArray {
        let margin = (config.encoder.conv_kernel_size - 1) / 2
        func layer(_ x: MLXArray, _ part: String, groups: Int = 1) -> MLXArray {
            let y = conv1d(x, weight("\(name).\(part).weight"), groups: groups)
            return weights["\(name).\(part).bias"].map { y + $0 } ?? y
        }
        let (kept, gate) = layer(x, "pointwise_conv1").split(axis: 2)
        var y = padded(kept * sigmoid(gate), widths: [0, .init(margin), 0])
        y = layer(y, "depthwise_conv", groups: y.dim(2))
        let mean = weight(name + ".batch_norm.running_mean"), variance = weight(name + ".batch_norm.running_var")
        y = (y - mean) * rsqrt(variance + Float(1e-5))
        y = weight(name + ".batch_norm.weight") * y + weight(name + ".batch_norm.bias")
        return layer(silu(y), "pointwise_conv2")
    }

    // MARK: Decoder

    /// The predictor's answer to the last token, and its next state. Nothing heard yet is a row of zeros.
    func predict(_ token: Int?, _ state: State?) -> (output: MLXArray, state: State) {
        var x = token.map { weight("decoder.prediction.embed.weight")[MLXArray([Int32($0)], [1, 1])] }
            ?? MLXArray.zeros([1, 1, config.decoder.prednet.pred_hidden], dtype: .float32)
        var next = State()
        for layer in 0..<config.decoder.prednet.pred_rnn_layers {
            let name = "decoder.prediction.dec_rnn.lstm.\(layer)"
            var gates = addMM(weight(name + ".bias"), x, weight(name + ".Wx").T)[.ellipsis, 0, 0...]
            if let state { gates = addMM(gates, state[layer].hidden, weight(name + ".Wh").T) }
            let parts = gates.split(parts: 4, axis: -1)
            let fresh = sigmoid(parts[0]) * tanh(parts[2])
            let cell = state.map { sigmoid(parts[1]) * $0[layer].cell + fresh } ?? fresh
            let hidden = sigmoid(parts[3]) * tanh(cell)
            next.append((hidden, cell))
            x = hidden.expandedDimensions(axis: 1)
        }
        return (x.asType(.float32), next.map { ($0.hidden.asType(.float32), $0.cell.asType(.float32)) })
    }

    /// Scores for every token, blank, and every step length.
    func score(_ step: MLXArray, _ predicted: MLXArray) -> MLXArray {
        let sum = linear(step, "joint.enc").expandedDimensions(axis: 2) + linear(predicted, "joint.pred").expandedDimensions(axis: 1)
        return linear(maximum(sum, Float(0)), "joint.joint_net.2")
    }
}
