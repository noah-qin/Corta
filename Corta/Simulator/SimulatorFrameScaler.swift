// Copyright 2026 Noah Qin
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0

import Metal
import MetalPerformanceShaders
import os

/// Owned by the serial render queue. Reuse the same kernel so a stable
/// viewport needs no new resampling coefficients on subsequent frames.
nonisolated final class SimulatorFrameScaler {
    private let pipeline: MTLRenderPipelineState
    private var downsampler: MPSImageLanczosScale?

    init?(device: MTLDevice) {
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            guard let vertexFn = library.makeFunction(name: "simVertex"),
                let fragmentFn = library.makeFunction(name: "simFragment")
            else {
                SimulatorMetalRenderer.logger.error("Failed to locate simVertex/simFragment in compiled Metal library")
                return nil
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFn
            descriptor.fragmentFunction = fragmentFn
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            SimulatorMetalRenderer.logger.error(
                "Failed to compile simulator Metal pipeline: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func encode(
        _ texture: MTLTexture, into output: MTLTexture, buffer: MTLCommandBuffer, isAndroid: Bool
    ) -> Bool {
        // A single high-quality pass preserves fine strokes on dense phone
        // and tablet screens. Native size and power saving keep the render path.
        if !output.isFramebufferOnly, output.usage.contains(.shaderWrite),
           texture.width > output.width || texture.height > output.height,
           MPSSupportsMTLDevice(buffer.device) {
            let scaler = downsampler ?? MPSImageLanczosScale(device: buffer.device)
            if downsampler == nil {
                // Zero padding darkens the first and last rows of an opaque screen.
                scaler.edgeMode = .clamp
                downsampler = scaler
            }
            scaler.encode(commandBuffer: buffer, sourceTexture: texture, destinationTexture: output)
            return true
        }

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = output
        passDescriptor.colorAttachments[0].loadAction = .dontCare
        passDescriptor.colorAttachments[0].storeAction = .store

        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return false
        }
        // The Android stream is already filtered once by the emulator.
        // Narrow the box for modest reductions. Restore the full footprint
        // at 2x and above to avoid aliasing, and for the iOS fallback.
        let scale = max(Float(texture.width) / Float(max(1, output.width)),
                        Float(texture.height) / Float(max(1, output.height)))
        var uniforms = RenderUniforms(
            texelSize: SIMD2<Float>(
                1.0 / Float(max(1, texture.width)),
                1.0 / Float(max(1, texture.height))),
            pixelScale: SIMD2<Float>(
                Float(texture.width) / Float(max(1, output.width)),
                Float(texture.height) / Float(max(1, output.height))),
            footprintScale: isAndroid ? min(1, max(0.78, scale - 1)) : 1)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct RenderUniforms {
        float2 texelSize;
        float2 pixelScale;
        float footprintScale;
    };

    vertex VertexOut simVertex(uint vid [[vertex_id]]) {
        float2 positions[3] = {
            float2(-1.0,  1.0),
            float2( 3.0,  1.0),
            float2(-1.0, -3.0)
        };
        float2 baseUVs[3] = {
            float2(0.0, 0.0),
            float2(2.0, 0.0),
            float2(0.0, 2.0)
        };
        VertexOut out;
        out.position = float4(positions[vid], 0.0, 1.0);
        out.uv = baseUVs[vid];
        return out;
    }

    fragment float4 simFragment(
        VertexOut in [[stage_in]],
        texture2d<float> tex [[texture(0)]],
        constant RenderUniforms& u [[buffer(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        // Preserve exact texels at 1:1. For fractional Android resampling use
        // separable Catmull-Rom with a local clamp to prevent ringing on text.
        float scale = max(u.pixelScale.x, u.pixelScale.y);
        if (u.footprintScale < 1.0 && scale < 1.5 && any(abs(u.pixelScale - 1.0) > 0.001)) {
            float2 px = in.uv / u.texelSize - 0.5;
            float2 t = fract(px), a = 1.0 - t;
            float2 w0 = -0.5 * t * a * a;
            float2 w3 = -0.5 * a * t * t;
            float2 w1 = 1.0 + t * t * (1.5 * t - 2.5);
            float2 w2 = 1.0 - w0 - w1 - w3;
            float2 weights[4] = {w0, w1, w2, w3};
            float3 result = 0.0, lo = 1.0, hi = 0.0;
            for (int y = 0; y < 4; y++) {
                for (int x = 0; x < 4; x++) {
                    float2 uv = (floor(px) + float2(x, y) - 0.5) * u.texelSize;
                    float3 sample = tex.sample(s, uv).rgb;
                    result += sample * weights[x].x * weights[y].y;
                    if (x >= 1 && x <= 2 && y >= 1 && y <= 2) {
                        lo = min(lo, sample);
                        hi = max(hi, sample);
                    }
                }
            }
            return float4(clamp(result, lo, hi), 1.0);
        }
        if (scale <= 1.15) {
            float4 c = tex.sample(s, in.uv);
            return float4(c.rgb * c.a, 1.0);
        }

        int tapsX = u.pixelScale.x <= 1.15 ? 1 : clamp(int(ceil(u.pixelScale.x * 0.6)), 2, 4);
        int tapsY = u.pixelScale.y <= 1.15 ? 1 : clamp(int(ceil(u.pixelScale.y * 0.6)), 2, 4);
        float2 footprint = u.pixelScale * u.texelSize * u.footprintScale;
        float2 stepUV = float2(
            tapsX > 1 ? footprint.x / float(tapsX) : 0.0,
            tapsY > 1 ? footprint.y / float(tapsY) : 0.0
        );
        float2 startUV = in.uv - 0.5 * float2(float(tapsX - 1), float(tapsY - 1)) * stepUV;

        float3 accum = float3(0.0);
        for (int y = 0; y < tapsY; ++y) {
            for (int x = 0; x < tapsX; ++x) {
                float2 sampleUV = startUV + float2(float(x), float(y)) * stepUV;
                float4 c = tex.sample(s, sampleUV);
                accum += c.rgb * c.a;
            }
        }
        float3 rgb = accum / float(tapsX * tapsY);
        return float4(rgb, 1.0);
    }
    """

    private struct RenderUniforms {
        var texelSize: SIMD2<Float>
        var pixelScale: SIMD2<Float>
        var footprintScale: Float
    }
}
