// Run with a configured external keyboard connected and protection enabled.
import Foundation
import IOKit.hid

func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

let check = Process()
check.executableURL = URL(fileURLWithPath: "/bin/launchctl")
check.arguments = ["print", "system/local.tango.macbglive.keyboard-helper"]
let pipe = Pipe()
check.standardOutput = pipe
try check.run()
let output = pipe.fileHandleForReading.readDataToEndOfFile()
check.waitUntilExit()
let lines = String(decoding: output, as: UTF8.self).components(separatedBy: .newlines).map {
    $0.trimmingCharacters(in: .whitespaces)
}
guard check.terminationStatus == 0,
      lines.contains(where: { $0.hasPrefix("program identifier = Contents/MacOS/TactoraKeyboardHelper ") }),
      lines.contains("parent bundle identifier = local.tango.macbglive"),
      let pidLine = lines.first(where: { $0.hasPrefix("pid = ") }),
      let pid = Int(pidLine.dropFirst(6)) else {
    print("FAIL: installed keyboard service is not running")
    exit(1)
}
var iterator: io_iterator_t = 0
guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS else { exit(1) }
defer { IOObjectRelease(iterator) }
var confirmed = false
while true {
    let device = IOIteratorNext(iterator)
    guard device != 0 else { break }
    defer { IOObjectRelease(device) }
    guard (property(device, "Built-In") as? NSNumber)?.boolValue == true,
          property(device, "PrimaryUsagePage") as? Int == 1,
          property(device, "PrimaryUsage") as? Int == 6 else { continue }
    var children: io_iterator_t = 0
    guard IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &children) == KERN_SUCCESS else { continue }
    defer { IOObjectRelease(children) }
    while true {
        let client = IOIteratorNext(children)
        guard client != 0 else { break }
        defer { IOObjectRelease(client) }
        guard IOObjectConformsTo(client, "IOHIDLibUserClient") != 0,
              let creator = property(client, "IOUserClientCreator") as? String,
              creator.hasPrefix("pid \(pid),"),
              let debug = property(client, "DebugState") as? [String: Any],
              debug["ClientOpened"] as? Bool == true,
              let openOptions = debug["ClientOptions"] as? UInt32,
              openOptions & UInt32(kIOHIDOptionsTypeSeizeDevice) != 0 else { continue }
        print("PASS: installed helper holds exclusive access to", property(device, "Product") as? String ?? "built-in keyboard")
        confirmed = true
        break
    }
}
if !confirmed {
    print("FAIL: installed helper has no confirmed exclusive handle on the built-in device")
    exit(1)
}
