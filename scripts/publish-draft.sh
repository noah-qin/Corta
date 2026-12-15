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

# Release has already verified the tag and the signed package. A retry may
# produce different signed bytes for the same commit. Publish only the exact
# pair of assets and release notes checked on this attempt.
set -euo pipefail
tag=$1
name=$2
archive=$3
notes=$4
test "$archive" = "Corta-${tag#v}.dmg"
shasum -a 256 -c "$archive.sha256"
digest=$(shasum -a 256 "$archive" | cut -d' ' -f1)
grep -Fxq "SHA-256  $digest" "$notes"
verify=$(mktemp -d "$RUNNER_TEMP/corta-draft.XXXXXXXX")
if gh release view "$tag" --json isDraft > "$verify/status"; then
  jq -e '.isDraft == true' "$verify/status" >/dev/null || {
    echo "::error::$tag is already published; refusing to replace its signed bytes"
    exit 1
  }
  gh release edit "$tag" --draft --title "$name" --notes-file "$notes"
else
  gh release create "$tag" --verify-tag --draft --title "$name" --notes-file "$notes"
fi

check_draft() {
  gh release view "$tag" --json isDraft,isPrerelease,name,body,assets |
    jq -e --arg name "$name" --rawfile notes "$notes" --arg archive "$archive" '
      def normalized: gsub("\r\n"; "\n") | sub("\n+$"; "");
      .isDraft == true and .isPrerelease == false and .name == $name and
      (.body | normalized) == ($notes | normalized) and
      ([.assets[].name] - [$archive, ($archive + ".sha256")] | length == 0)
    ' >/dev/null
}
check_draft
gh release upload "$tag" "$archive" "$archive.sha256" --clobber
gh release download "$tag" --dir "$verify" --pattern "$archive" --pattern "$archive.sha256"
cmp "$archive" "$verify/$archive"
cmp "$archive.sha256" "$verify/$archive.sha256"
check_draft
gh release edit "$tag" --draft=false --latest
