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

# Actions custom shell. Keep the default bash -e semantics and exit status,
# including when a test fails before producing a result bundle.
set -eu
label=$1
SECONDS=0
status=0
bash -e "$2" || status=$?
printf '%s: %ss (exit %s)\n' "$label" "$SECONDS" "$status" | tee -a "$GITHUB_STEP_SUMMARY"
exit "$status"
