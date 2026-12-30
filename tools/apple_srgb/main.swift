// The runner's SRGBProject (#1293) against the real engine; see
// tools/check_apple_srgb.sh.
import Cocoa
import FlutterMacOS

var failed = false
func check(_ name: String, _ ok: Bool) {
  print((ok ? "✅ " : "❌ ") + "sRGB window: " + name)
  if !ok { failed = true }
}

let getter = NSSelectorFromString("enableWideGamut")
check("the engine's project has enableWideGamut", FlutterDartProject.instancesRespond(to: getter))

let chosen = SRGBProject.chosen()
check("the runner chooses its own project", chosen is SRGBProject)
check("it answers no", chosen?.value(forKey: "enableWideGamut") as? Bool == false)

// An engine may keep the getter and stop asking the project it is given.
var asked = false
let answer: @convention(block) (AnyObject) -> Bool = { _ in
  asked = true
  return false
}
if let method = class_getInstanceMethod(SRGBProject.self, getter) {
  method_setImplementation(method, imp_implementationWithBlock(answer))
}
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
_ = FlutterViewController(project: SRGBProject()).view
check("the engine asks it for the view", asked)

exit(failed ? 1 : 0)
