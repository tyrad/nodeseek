// 桌面小组件不在无障碍树里，用 Vision 读截图中指定区域的文字。
// 用法：widget-ocr <png> <x> <y> <宽> <高>（像素，左上角为原点），输出 JSON 文本块。
import AppKit
import Vision

let args = CommandLine.arguments
guard args.count == 6, let image = NSImage(contentsOfFile: args[1]),
      let full = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write("用法：widget-ocr <png> <x> <y> <宽> <高>\n".data(using: .utf8)!)
    exit(2)
}
let rect = CGRect(x: Double(args[2])!, y: Double(args[3])!, width: Double(args[4])!, height: Double(args[5])!)
guard let crop = full.cropping(to: rect) else { exit(2) }

let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
request.usesLanguageCorrection = false
try VNImageRequestHandler(cgImage: crop).perform([request])

let width = Double(crop.width), height = Double(crop.height)
// 把裁出的区域画进 RGBA 缓冲区，用来判断每块文字的颜色。
let pixelWidth = crop.width, pixelHeight = crop.height
var pixels = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
pixels.withUnsafeMutableBytes { buffer in
    let context = CGContext(data: buffer.baseAddress, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                            bytesPerRow: pixelWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(crop, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
}

/// 文字区域里饱和像素的平均色相（0～360）；黑白灰文字返回 nil。
func hue(in box: CGRect) -> Double? {
    var red = 0.0, green = 0.0, blue = 0.0, count = 0, total = 0
    for row in max(0, Int(box.minY))..<min(pixelHeight, Int(box.maxY)) {
        for column in max(0, Int(box.minX))..<min(pixelWidth, Int(box.maxX)) {
            let index = (row * pixelWidth + column) * 4
            let r = Double(pixels[index]) / 255, g = Double(pixels[index + 1]) / 255, b = Double(pixels[index + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b)
            total += 1
            guard high > 0.2, high - low > 0.3 else { continue }
            red += r; green += g; blue += b; count += 1
        }
    }
    guard total > 0, Double(count) / Double(total) > 0.04 else { return nil }
    let r = red / Double(count), g = green / Double(count), b = blue / Double(count)
    let high = max(r, g, b), delta = high - min(r, g, b)
    var degrees: Double
    if high == r { degrees = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
    else if high == g { degrees = 60 * ((b - r) / delta + 2) }
    else { degrees = 60 * ((r - g) / delta + 4) }
    return degrees < 0 ? degrees + 360 : degrees
}
let blocks: [[String: Any]] = (request.results ?? []).compactMap { observation in
    guard let text = observation.topCandidates(1).first?.string else { return nil }
    let box = observation.boundingBox
    let frame = CGRect(x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width, height: box.height * height)
    var block: [String: Any] = ["text": text, "x": frame.minX, "y": frame.minY, "w": frame.width, "h": frame.height]
    if let tint = hue(in: frame) { block["hue"] = tint }
    return block
}
let data = try JSONSerialization.data(withJSONObject: blocks)
print(String(data: data, encoding: .utf8)!)
