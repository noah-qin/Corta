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

import Darwin

/// Keep a reviewed directory open until posix_spawn consumes the file
/// action. Directory aliases were resolved during review. A new link in
/// any component must not redirect the child, even between check and use.
public final class ResolvedDirectory: Sendable {
    public let path: String
    let descriptor: Int32

    public init(path: String) throws(PTYError) {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw .spawnFailed(code: EINVAL) }
        let fd = open(path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw .spawnFailed(code: errno) }
        self.path = path
        descriptor = fd
        try validate()
    }

    /// An open descriptor can outlive its pathname. Reject moves and
    /// removals instead of handing a login shell an unlinked directory.
    func validate() throws(PTYError) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .spawnFailed(code: errno) }
        guard info.st_nlink > 0 else { throw .spawnFailed(code: ESTALE) }
        var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let status = bytes.withUnsafeMutableBufferPointer { fcntl(descriptor, F_GETPATH, $0.baseAddress!) }
        guard status == 0 else { throw .spawnFailed(code: errno) }
        let current = bytes.withUnsafeBufferPointer { String(validatingCString: $0.baseAddress!) }
        guard current == path else { throw .spawnFailed(code: ESTALE) }
    }

    deinit { close(descriptor) }
}
