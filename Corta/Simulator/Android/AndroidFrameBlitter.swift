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

import IOSurface
import Metal

/// A page-aligned mapping can back a shared Metal buffer on a unified-memory
/// device. Snapshot it into one of the three owned surfaces in a single blit.
/// The stream serializes encoding and retains the mapping until completion.
nonisolated final class AndroidFrameBlitter {
    private let queue: MTLCommandQueue
    private let source: MTLBuffer
    private var targets: [(IOSurface, MTLTexture)] = []

    init?(base: UnsafeMutableRawPointer, allocation: Int) {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              let queue = device.makeCommandQueue(),
              let buffer = device.makeBuffer(bytesNoCopy: base, length: allocation,
                                             options: .storageModeShared, deallocator: nil) else { return nil }
        self.queue = queue
        source = buffer
    }

    func copy(into target: IOSurface) -> MTLCommandBuffer? {
        let stride = target.width * 4
        guard stride * target.height <= source.length, let texture = texture(for: target),
              let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeBlitCommandEncoder() else { return nil }
        encoder.copy(from: source, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: 0,
                     sourceSize: MTLSize(width: target.width, height: target.height, depth: 1),
                     to: texture, destinationSlice: 0, destinationLevel: 0,
                     destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        encoder.endEncoding()
        return buffer
    }

    private func texture(for target: IOSurface) -> MTLTexture? {
        if let cached = targets.first(where: { $0.0 === target }) { return cached.1 }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: target.width, height: target.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = queue.device.makeTexture(descriptor: descriptor, iosurface: target, plane: 0)
        else { return nil }
        if targets.count == 3 { targets.removeFirst() }
        targets.append((target, texture))
        return texture
    }
}
