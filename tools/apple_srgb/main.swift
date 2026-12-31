// The runner's WideColour (#1293) against the real engine; see
// tools/check_apple_srgb.sh.
import Cocoa
import FlutterMacOS

var failed = false
func check(_ name: String, _ ok: Bool) {
  print((ok ? "✅ " : "❌ ") + "sRGB window: " + name)
  if !ok { failed = true }
}

let getter = NSSelectorFromString("enableWideGamut")
let method = class_getInstanceMethod(FlutterDartProject.self, getter)
check("the engine's project has enableWideGamut", method != nil)
let engines = method.map(method_getImplementation)

_ = WideColour.off
check("the getter is replaced", method.map(method_getImplementation) != engines)
let project = FlutterDartProject()
check("it answers no", project.value(forKey: "enableWideGamut") as? Bool == false)

// An engine may keep the getter and stop asking the project.
var asked = false
let answer: @convention(block) (AnyObject) -> Bool = { _ in
  asked = true
  return false
}
if let method { method_setImplementation(method, imp_implementationWithBlock(answer)) }
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
_ = FlutterViewController().view
check("the engine asks it for the view", asked)

exit(failed ? 1 : 0)
