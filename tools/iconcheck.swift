import AppKit

// 看系统（IconServices/LaunchServices）真正解析出来的图标是什么，和 Finder 显示的一致
let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/Applications/Berth.app"
let out = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "/tmp/berth-resolved-icon.png"
let img = NSWorkspace.shared.icon(forFile: path)
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
let sized = NSImage(size: NSSize(width: 256, height: 256))
sized.addRepresentation(rep)
let final = NSBitmapImageRep(data: sized.tiffRepresentation!)!
try! final.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("解析出的图标 \(Int(img.size.width))x\(Int(img.size.height)) → \(out)")
