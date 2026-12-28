#!/bin/bash
# Copyright 2026 Noah Qin
# SPDX-License-Identifier: Apache-2.0
set -eu
cd "$(dirname "$0")"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export PATH="$JAVA_HOME/bin:$PATH"
sdk="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/${BUILD_TOOLS:-36.0.0}"
android="$sdk/platforms/${ANDROID_PLATFORM:-android-37.0}/android.jar"
out="$(mktemp -d "${TMPDIR:-/tmp}/corta-probe.XXXXXX")"
javac --release 11 -classpath "$android" -d "$out" Probe.java
"$tools/d8" --min-api 30 --lib "$android" --output "$out" "$out"/dev/noahqin/corta/probe/*.class
"$tools/aapt2" link -I "$android" --manifest AndroidManifest.xml -o "$out/unsigned.apk"
(cd "$out" && zip -q unsigned.apk classes.dex)
"$tools/zipalign" -f 4 "$out/unsigned.apk" "$out/aligned.apk"
# Disposable fixture signing identity scoped to this build.
keytool -genkeypair -keystore "$out/fixture.jks" -storepass android -keypass android \
    -alias fixture -keyalg RSA -validity 2 -dname 'CN=Disposable Android test'
"$tools/apksigner" sign --ks "$out/fixture.jks" --ks-pass pass:android \
    --out "$out/CortaProbe.apk" "$out/aligned.apk"
echo "$out/CortaProbe.apk"
