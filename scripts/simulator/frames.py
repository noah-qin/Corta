#!/usr/bin/env python3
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

"""Summarize one window's CORTA_SIMULATOR_METRICS trace without image or input content."""

import math
import sys
from collections import defaultdict


def percentile(samples, fraction):
    values = sorted(samples)
    if not values:
        return "-"
    return f"{values[max(0, math.ceil(fraction * len(values)) - 1)]:.2f}"


class ResponseTimes:
    """Pair a controlled probe's color change with the drawable that used that exact frame."""

    def __init__(self):
        self.probes = {}
        self.transports = []
        self.matches = []
        self.submissions = defaultdict(list)
        self.completed = {}
        self.shown = {}

    def record(self, kind, parts):
        if kind == "probe":
            self.probes[int(parts[1])] = float(parts[2])
        elif kind == "transport":
            self.transports.append((float(parts[1]), float(parts[2])))
        elif kind == "match":
            self.matches.append(float(parts[1]))
        elif kind == "map":
            self.submissions[float(parts[1])].append(float(parts[2]))
        elif kind == "gpu" and parts[1] == "android":
            self.completed[float(parts[2])] = float(parts[4])
        elif kind == "frame" and parts[1] == "android":
            self.shown[float(parts[2])] = float(parts[3])

    def report(self):
        if not self.probes:
            return
        timings = []
        starts = sorted(self.probes.items())
        for pos, (index, t0) in enumerate(starts):
            if index == 0:  # warm-up establishes the gRPC stream
                continue
            limit = starts[pos + 1][1] if pos + 1 < len(starts) else t0 + 1
            t1 = next((end for start, end in sorted(self.transports) if t0 <= start < limit), None)
            matches = [t for t in self.matches if t0 <= t < limit]
            if t1 is None or len(matches) != 1:
                continue
            t2 = matches[0]
            for key in sorted(self.submissions[t2]):
                t3 = self.completed.get(key, 0)
                t4 = self.shown.get(key, 0)
                if t0 <= t1 <= t2 <= key <= t3 <= t4 < limit:
                    timings.append((t1 - t0, t2 - t1, t3 - t2, t4 - t3, t4 - t0))
                    break
        print("matched warm input responses", len(timings), "of", len(self.probes) - int(0 in self.probes))
        for name, column in zip(("inject-write", "write-receive", "receive-GPU", "GPU-present", "inject-present"),
                                zip(*timings)):
            ms = [s * 1000 for s in column]
            print(name, "ms p50/p95", percentile(ms, 0.5), percentile(ms, 0.95))


def analyze(lines):
    responses = ResponseTimes()
    frames = defaultdict(list)
    gpu = defaultdict(list)
    events = defaultdict(int)
    dropped = defaultdict(int)
    interval = {}
    for line in lines:
        if line.startswith(("Corta animation start ", "Corta animation end ")):
            parts = line.split()
            interval[parts[2]] = float(parts[3])
        if not line.startswith("sim-"):
            continue
        parts = line.split()
        kind = parts[0][4:]
        events[kind] += 1
        try:
            responses.record(kind, parts)
            if kind == "frame":
                _, platform, submitted, presented = parts
                if float(presented) > 0:
                    frames[platform].append((float(presented), float(submitted)))
                else:
                    dropped[platform] += 1
            elif kind == "gpu":
                _, platform, _, start, end = parts
                if float(end) >= float(start) > 0:
                    gpu[platform].append((float(end) - float(start)) * 1000)
        except (ValueError, IndexError):
            events["malformed"] += 1
    print(dict(events))
    responses.report()
    for platform in sorted(set(frames) | set(dropped) | set(gpu)):
        shown = sorted(frames[platform])
        if "start" in interval and "end" in interval:
            shown = [(end, start) for end, start in shown if interval["start"] <= start <= end <= interval["end"]]
            print("steady animation interval, drops and GPU times include setup and teardown")
        delays = [(end - start) * 1000 for end, start in shown]
        intervals = [(b[0] - a[0]) * 1000 for a, b in zip(shown, shown[1:])]
        elapsed = sum(intervals) / 1000
        print(platform, "presented", len(shown), "dropped", dropped[platform])
        if elapsed:
            print(f"first-to-last {elapsed:.3f} s, {len(intervals) / elapsed:.2f} fps")
        for label, samples in [("interval", intervals), ("submit to present", delays), ("GPU", gpu[platform])]:
            print(label, "ms p50/p95/p99", *(percentile(samples, p) for p in (0.5, 0.95, 0.99)))


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8", errors="replace") as trace:
        analyze(trace)
