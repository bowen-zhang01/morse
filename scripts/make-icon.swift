// Makes every size of the app icon from one picture: the PNGs in
// Resources/Assets.xcassets/AppIcon.appiconset and the README's
// docs/images/icon.png. From the top of the repository:
//
//   swift -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk \
//         scripts/make-icon.swift <picture.png> [<simpler one for 32 pixels and less>]
//
// The picture is square, 1024 pixels or more to a side, and fills its corners:
// macOS rounds an app icon itself (CLAUDE.md, "The app icon must fill its whole
// canvas").
import CoreImage
import SwiftUI

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func picture(_ path: String) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("cannot read \(path)") }
    guard image.width == image.height, image.width >= 1024 else {
        fatalError("\(path) is \(image.width) × \(image.height), not a square of 1024 or more")
    }
    return image
}

/// Brought down by Lanczos, in linear light, or bright edges go dull. A detailed
/// picture loses its edges all the same when it gets small; `sharpen` brings some
/// of them back. One drawn for small sizes would only get an outline from it.
func scaled(_ image: CGImage, to size: Int, sharpen: Bool) -> CGImage {
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
    var result = CIImage(cgImage: image)
    if image.width != size {
        // Beyond its edges the picture goes on as it ends there, or the outermost
        // pixels would mix with nothing.
        result = result.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: Double(size) / Double(image.width), kCIInputAspectRatioKey: 1,
        ])
        if sharpen {
            result = result.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.35, kCIInputRadiusKey: 0.8])
        }
    }
    return context.createCGImage(result, from: CGRect(x: 0, y: 0, width: size, height: size), format: .RGBA8, colorSpace: space)!
}

/// Without transparency, as an app icon is; or rounded, as macOS shows it, for
/// GitHub, where nothing does that.
func finished(_ image: CGImage, rounded: Bool) -> CGImage {
    let side = CGFloat(image.width), box = CGRect(x: 0, y: 0, width: side, height: side)
    let alpha: CGImageAlphaInfo = rounded ? .premultipliedLast : .noneSkipLast
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: alpha.rawValue)!
    if rounded {
        context.addPath(RoundedRectangle(cornerRadius: side * 0.2227, style: .continuous).path(in: box).cgPath)
        context.clip()
    }
    context.draw(image, in: box)
    return context.makeImage()!
}

func write(_ image: CGImage, to path: String) {
    let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { fatalError("could not write \(path)") }
    print(path)
}

let paths = CommandLine.arguments.dropFirst()
guard let first = paths.first else { fatalError("no picture given") }
let large = picture(first), small = paths.count > 1 ? picture(paths.last!) : nil
for size in [16, 32, 64, 128, 256, 512, 1024] {
    let simpler = size <= 32 ? small : nil
    write(finished(scaled(simpler ?? large, to: size, sharpen: size <= 64 && simpler == nil), rounded: false),
          to: "Resources/Assets.xcassets/AppIcon.appiconset/icon_\(size).png")
}
write(finished(scaled(large, to: 256, sharpen: false), rounded: true), to: "docs/images/icon.png")
