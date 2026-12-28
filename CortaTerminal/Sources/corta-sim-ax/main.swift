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

import AppKit
import Darwin
import Foundation
import ObjectiveC

// Keep Xcode's version-dependent AX bridge and its global translator in a
// short-lived process. The host imposes its own deadline and output limit.
private func lookupIMP<T>(_ object: AnyObject, _ selector: Selector, _ type: T.Type) -> T {
    guard let cls = object_getClass(object), let entry = class_getInstanceMethod(cls, selector) else { exit(2) }
    return unsafeBitCast(method_getImplementation(entry), to: type)
}

private func get(_ object: AnyObject, _ name: String) -> AnyObject? {
    typealias Call = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    let selector = NSSelectorFromString(name)
    return lookupIMP(object, selector, Call.self)(object, selector)?.takeUnretainedValue()
}

private func attribute(_ object: AnyObject, _ name: String) -> AnyObject? {
    typealias Call = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    let selector = NSSelectorFromString("accessibilityAttributeValue:")
    return lookupIMP(object, selector, Call.self)(object, selector, name as NSString)?.takeUnretainedValue()
}

private func frame(_ element: AnyObject) -> CGRect {
    typealias Call = @convention(c) (AnyObject, Selector) -> CGRect
    let selector = NSSelectorFromString("accessibilityFrame")
    return lookupIMP(element, selector, Call.self)(element, selector)
}

private final class Reply: @unchecked Sendable {
    let ready = DispatchSemaphore(value: 0)
    var response: AnyObject?
}

private final class Bridge: NSObject {
    private let device: NSObject
    var editing = false
    private var deadline = ContinuousClock.now + .seconds(10)

    init(device: NSObject) { self.device = device }

    @objc(accessibilityTranslationRootParentWithToken:)
    func root(_ token: AnyObject) -> AnyObject? { nil }

    @objc(accessibilityTranslationConvertPlatformFrameToSystem:withToken:)
    func convert(_ rect: CGRect, token: AnyObject) -> CGRect { rect }

    @objc(accessibilityTranslationDelegateBridgeCallbackWithToken:)
    func callback(_ token: AnyObject) -> AnyObject {
        let block: @convention(block) (AnyObject) -> AnyObject? = { [self] request in
            guard ContinuousClock.now < deadline else { exit(editing ? 4 : 2) }
            typealias Handler = @convention(block) (AnyObject?) -> Void
            typealias Call = @convention(c) (AnyObject, Selector, AnyObject, DispatchQueue, @escaping Handler) -> Void
            let selector = NSSelectorFromString("sendAccessibilityRequestAsync:completionQueue:completionHandler:")
            let reply = Reply()
            lookupIMP(device, selector, Call.self)(device, selector, request, .global(qos: .userInitiated)) { value in
                reply.response = value
                reply.ready.signal()
            }
            guard reply.ready.wait(timeout: .now() + 3) == .success else { exit(editing ? 4 : 2) }
            return reply.response
        }
        return block as AnyObject
    }

    private var registered = false
    private let token = UUID().uuidString as NSString

    func application(display: UInt32) -> AnyObject? {
        deadline = ContinuousClock.now + .seconds(10)
        guard let cls: AnyClass = NSClassFromString("AXPTranslator"),
            let translator = get(cls, "sharedInstance") as? NSObject else { return nil }
        if !registered {
            translator.setValue(true, forKey: "supportsDelegateTokens")
            translator.setValue(self, forKey: "bridgeTokenDelegate")
            typealias Register = @convention(c) (AnyObject, Selector, AnyObject, UInt, UInt, NSString) -> Void
            let register = NSSelectorFromString(
                "registerBridgeTokenDelegate:requestResolvingBehavior:cachedTreeClientType:forToken:")
            lookupIMP(translator, register, Register.self)(translator, register, self, 0, 0, token)
            registered = true
        }
        typealias Front = @convention(c) (AnyObject, Selector, UInt32, NSString) -> Unmanaged<AnyObject>?
        let front = NSSelectorFromString("frontmostApplicationWithDisplayId:bridgeDelegateToken:")
        guard let translation = lookupIMP(translator, front, Front.self)(
            translator, front, display, token)?.takeUnretainedValue()
        else { return nil }
        let convert = NSSelectorFromString("macPlatformElementFromTranslation:")
        typealias Convert = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<AnyObject>?
        return lookupIMP(translator, convert, Convert.self)(translator, convert, translation)?.takeUnretainedValue()
    }
}

private func simulator(_ id: UUID, developer: String) -> NSObject? {
    guard dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW) != nil,
        dlopen("/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/"
            + "AccessibilityPlatformTranslation", RTLD_NOW) != nil,
        let cls: AnyClass = NSClassFromString("SimServiceContext") else { return nil }
    typealias Context = @convention(c) (
        AnyObject, Selector, NSString, UnsafeMutablePointer<NSError?>?
    ) -> Unmanaged<AnyObject>?
    typealias Devices = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Unmanaged<AnyObject>?
    let shared = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:")
    let devices = NSSelectorFromString("defaultDeviceSetWithError:")
    guard let context = lookupIMP(cls, shared, Context.self)(
        cls, shared, developer as NSString, nil)?.takeUnretainedValue(),
        let set = lookupIMP(context, devices, Devices.self)(context, devices, nil)?.takeUnretainedValue(),
        let all = get(set, "devicesByUDID") as? NSDictionary else { return nil }
    return all[id as NSUUID] as? NSObject
}

private func insert(_ text: String, into field: AnyObject) -> Never {
    guard (attribute(field, "AXFocused") as? NSNumber)?.boolValue == true,
        let value = attribute(field, "AXValue") as? String,
        let range = (attribute(field, "AXSelectedTextRange") as? NSValue)?.rangeValue else { exit(3) }
    let placeholder = attribute(field, "AXPlaceholderValue") as? String
    let original = (value == placeholder && range == NSRange(location: 0, length: 0)) ? "" : value
    guard original.utf8.count <= 65536, let selection = Range(range, in: original) else { exit(3) }
    let expected = original.replacingCharacters(in: selection, with: text)
    typealias SetValue = @convention(c) (AnyObject, Selector, NSString, NSString) -> Void
    let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
    lookupIMP(field, set, SetValue.self)(field, set, expected as NSString, "AXValue")
    for _ in 0..<8 {
        if attribute(field, "AXValue") as? String == expected { exit(0) }
        Thread.sleep(forTimeInterval: 0.05)
    }
    // The app may have transformed or rejected the new value. Never send it twice.
    exit(4)
}

private func inputText() throws -> String {
    guard let bytes = try FileHandle.standardInput.read(upToCount: 4097),
        (1...4096).contains(bytes.count), let string = String(data: bytes, encoding: .utf8) else { exit(3) }
    return string
}

private func run() throws {
    let args = CommandLine.arguments
    if args.dropFirst().first == "--record-video" { try SimulatorVideo.run(args) }
    guard (4...5).contains(args.count), let id = UUID(uuidString: args[1]),
        ["inspect", "serve", "insert"].contains(args[3]),
        let display = UInt32(args.count == 5 ? args[4] : "0"),
        let device = simulator(id, developer: args[2]) else { exit(2) }
    let bridge = Bridge(device: device)
    if args[3] == "serve" {
        // Bounded reuse amortizes framework loading. Refresh the foreground app
        // on every request, including across app switches.
        for _ in 0..<16 {
            guard readLine() == "inspect" else { return }
            try autoreleasepool { try inspect(bridge, display: display, text: nil) }
            try FileHandle.standardOutput.write(contentsOf: Data([10]))
        }
    } else {
        try inspect(bridge, display: display, text: args[3] == "insert" ? try inputText() : nil)
    }
}

private func inspect(_ bridge: Bridge, display: UInt32, text: String?) throws {
    defer { withExtendedLifetime(bridge) {} }
    guard let app = bridge.application(display: display) else { exit(5) }
    let area = frame(app)
    guard area.width > 0, area.height > 0 else { exit(6) }
    var result: [[String: Any]] = []
    var remaining = 400
    func visit(_ item: AnyObject, depth: Int) {
        guard depth < 32, remaining > 0 else { return }
        remaining -= 1
        let role = attribute(item, "AXRole") as? String ?? ""
        let subrole = attribute(item, "AXSubrole") as? String ?? ""
        guard !role.contains("Secure"), !subrole.contains("Secure"),
            (attribute(item, "AXProtectedContent") as? NSNumber)?.boolValue != true else { return }
        let rect = frame(item).intersection(area)
        if !rect.isEmpty {
            if let text {
                if ["AXTextField", "AXTextArea", "AXComboBox"].contains(role),
                    (attribute(item, "AXFocused") as? NSNumber)?.boolValue == true {
                    bridge.editing = true
                    insert(text, into: item)
                }
            } else {
                let label = get(item, "accessibilityLabel") as? String ?? ""
                let value = attribute(item, "AXValue") as? String ?? ""
                let name = attribute(item, "AXIdentifier") as? String ?? ""
                let title = [label, value == label ? "" : value].filter { !$0.isEmpty }.joined(separator: " ")
                let box = [(rect.minX - area.minX) / area.width, (rect.minY - area.minY) / area.height,
                           (rect.maxX - area.minX) / area.width, (rect.maxY - area.minY) / area.height]
                result.append(["text": String(title.prefix(256)), "identifier": String(name.prefix(160)),
                               "role": String(role.prefix(96)), "bounds": box, "depth": depth])
            }
        }
        if let children = attribute(item, "AXChildren") as? [AnyObject] {
            for child in children.prefix(remaining) where remaining > 0 { visit(child, depth: depth + 1) }
        }
    }
    visit(app, depth: 0)
    if text != nil { exit(3) }
    guard result.count > 1 || result.contains(where: {
        ($0["text"] as? String)?.isEmpty == false || ($0["identifier"] as? String)?.isEmpty == false
    }) else { exit(7) }
    try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: result))
}

do { try run() } catch { exit(2) }
