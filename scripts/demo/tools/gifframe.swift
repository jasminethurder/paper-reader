import Foundation
import ImageIO
import UniformTypeIdentifiers
// gifframe <in.gif> <index> <out.png>
let a = CommandLine.arguments
let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[1]) as CFURL, nil)!
print("frames:", CGImageSourceGetCount(src))
let img = CGImageSourceCreateImageAtIndex(src, Int(a[2])!, nil)!
let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[3]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
