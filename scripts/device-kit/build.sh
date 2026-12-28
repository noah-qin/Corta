#!/usr/bin/env bash
# Copyright 2026 Noah Qin
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0

# Build a small, independently loadable Swift adapter. Only linker metadata
# and type declarations are generated for DeviceKit. The app never links it.
set -euo pipefail
src="$SRCROOT/scripts/device-kit"
build="$TARGET_TEMP_DIR/CortaNativePoses"
dest="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$build" "$dest"
flags=(-swift-version 6 -parse-as-library -target "arm64-apple-macos${MACOSX_DEPLOYMENT_TARGET}" -sdk "$SDKROOT")
xcrun swiftc "${flags[@]}" -module-name DeviceKit -enable-library-evolution \
    -emit-module -emit-module-path "$build/DeviceKit.swiftmodule" \
    -emit-tbd -emit-tbd-path "$build/DeviceKit.tbd" \
    -Xfrontend -tbd-install_name -Xfrontend '@rpath/DeviceKit.framework/Versions/A/DeviceKit' \
    "$src/Declarations.swift"
xcrun swiftc "${flags[@]}" -O -I "$build" -module-name CortaNativePoses \
    -emit-library -Xlinker -install_name -Xlinker @rpath/CortaNativePoses.dylib \
    "$build/DeviceKit.tbd" "$src/Actions.swift" -o "$build/CortaNativePoses.dylib"
if [[ "${CODE_SIGNING_ALLOWED:-YES}" != "NO" ]]; then
    /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" \
        --options runtime --identifier dev.noahqin.Corta.NativePoses "$build/CortaNativePoses.dylib"
fi
cp "$build/CortaNativePoses.dylib" "$dest/CortaNativePoses.dylib"

# Isolate the optional canvas ABI. Nothing in the action bar depends
# on CoreDevice when a different version of Xcode is selected.
canvas="$build/Canvas"
mkdir -p "$canvas"
emit_declarations() {
    xcrun swiftc "${flags[@]}" -I "$canvas" -module-name "$1" -enable-library-evolution \
        -emit-module -emit-module-path "$canvas/$1.swiftmodule" \
        -emit-tbd -emit-tbd-path "$canvas/$1.tbd" -Xfrontend -tbd-install_name -Xfrontend "$2" \
        "$src/$3.swift"
}
frameworks=/Library/Developer/PrivateFrameworks
emit_declarations CoreDeviceUtilities \
    "$frameworks/CoreDeviceUtilities.framework/Versions/A/CoreDeviceUtilities" UtilityDeclarations
emit_declarations CoreDevice "$frameworks/CoreDevice.framework/Versions/A/CoreDevice" CoreDeclarations
emit_declarations DeviceKit '@rpath/DeviceKit.framework/Versions/A/DeviceKit' CanvasDeclarations
xcrun swiftc "${flags[@]}" -O -I "$canvas" -module-name CortaNativeCanvas \
    -emit-library -Xlinker -install_name -Xlinker @rpath/CortaNativeCanvas.dylib \
    "$canvas/CoreDeviceUtilities.tbd" "$canvas/CoreDevice.tbd" "$canvas/DeviceKit.tbd" \
    "$src/Canvas.swift" -o "$canvas/CortaNativeCanvas.dylib"
if [[ "${CODE_SIGNING_ALLOWED:-YES}" != "NO" ]]; then
    /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" \
        --options runtime --identifier dev.noahqin.Corta.NativeCanvas "$canvas/CortaNativeCanvas.dylib"
fi
cp "$canvas/CortaNativeCanvas.dylib" "$dest/CortaNativeCanvas.dylib"
