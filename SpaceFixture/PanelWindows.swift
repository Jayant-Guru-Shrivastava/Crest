import AppKit
import CoreGraphics
guard let pid=Int32(CommandLine.arguments.last ?? "") else { exit(2) }
let all=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
for item in all {
    guard (item[kCGWindowOwnerPID as String] as? Int32)==pid,
        (item[kCGWindowLayer as String] as? Int)==NSWindow.Level.floating.rawValue,
        let id=item[kCGWindowNumber as String] as? Int,
        let rect=item[kCGWindowBounds as String] as? [String:Double],
        rect["Width",default:0]>=150,rect["Height",default:0]>=60 else {continue}
    if let name=item[kCGWindowName as String] as? String,!name.isEmpty,name != "Picture in Picture"{continue}
    print(id)
}
