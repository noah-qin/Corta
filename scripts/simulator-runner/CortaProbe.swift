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

import SwiftUI

/// Optional test fixture. The runner never launches this application itself.
@main
struct CortaProbe: App {
    @State private var taps = 0

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 20) {
                Button("Test \(taps)") { taps += 1 }
                    .accessibilityIdentifier("corta.probe.button")
                TimelineView(.animation) { time in
                    Canvas { context, size in
                        // Move several display pixels per frame even after
                        // fitting the folded shell into a narrow Retina pane.
                        let offset = (time.date.timeIntervalSinceReferenceDate * 9.25)
                            .truncatingRemainder(dividingBy: 1)
                        for index in -1...21 {
                            let top = (CGFloat(index) + offset) * size.height / 20
                            let line = CGRect(x: 0, y: top, width: size.width, height: 5)
                            context.fill(Path(line), with: .color(.blue))
                        }
                    }
                }
                Text("Corta • 文字 123")
            }
            .padding()
            .overlay {
                if CommandLine.arguments.contains("--markers") {
                    GeometryReader { frame in
                        VStack(spacing: 0) {
                            Color.red.frame(height: frame.size.height * 0.22)
                            Spacer()
                            Color.green.frame(height: frame.size.height * 0.22)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
    }
}
