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

"""Gate the hosted Unit run on the counts recorded by Xcode."""
from pathlib import Path
import sys

from v2test.results import read_summary


def main(path):
    counts = read_summary(path)
    print("tests: total={totalTestCount} passed={passedTests} failed={failedTests} "
          "skipped={skippedTests} expected-failures={expectedFailures}".format(**counts))
    if not counts["passedTests"]:
        raise SystemExit("No passing tests in the Unit result")
    if counts["failedTests"] or counts["expectedFailures"]:
        raise SystemExit("Failures recorded in the Unit result")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
