import CoreImage
import Flutter
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // K12 Reader 自更新：把 IPA 地址交给 TrollStore 覆盖安装
    // （apple-magnifier://install?url=<IPA>，需在 TrollStore 设置里打开 URL Scheme Enabled）
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "K12Updater") {
      let channel = FlutterMethodChannel(
        name: "k12/updater", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "installIpa",
          let args = call.arguments as? [String: Any],
          let ipaUrl = args["ipaUrl"] as? String, !ipaUrl.isEmpty
        else {
          result(FlutterMethodNotImplemented)
          return
        }
        var comps = URLComponents()
        comps.scheme = "apple-magnifier"
        comps.host = "install"
        comps.queryItems = [URLQueryItem(name: "url", value: ipaUrl)]
        guard let url = comps.url else {
          result(false)
          return
        }
        DispatchQueue.main.async {
          UIApplication.shared.open(url, options: [:]) { ok in result(ok) }
        }
      }
    }
    // 「超清文档」边框检测：用苹果 Vision 的文档分割模型（iOS 15+），
    // 比亮块阈值更稳；Dart 侧不可用时会退回 DocQuadFinder。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "K12VisionQuad") {
      let channel = FlutterMethodChannel(
        name: "k12/vision_quad", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        let args = call.arguments as? [String: Any]
        switch call.method {
        case "detectFrame":
          guard let args = args,
            let typed = args["bytes"] as? FlutterStandardTypedData,
            let width = args["width"] as? Int,
            let height = args["height"] as? Int,
            let bytesPerRow = args["bytesPerRow"] as? Int
          else {
            result(nil)
            return
          }
          VisionDocQuadDetector.detectFrame(
            bgra: typed.data, width: width, height: height, bytesPerRow: bytesPerRow
          ) { quad in result(quad) }
        case "detectFile":
          guard let args = args, let path = args["path"] as? String, !path.isEmpty else {
            result(nil)
            return
          }
          VisionDocQuadDetector.detectFile(path: path) { quad in result(quad) }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    // 「超清文档」成片矫正增强：苹果 Vision 找四角 + Core Image 透视拉正、
    // 提白去阴影、锐化、黑白/彩色增强，产出一张扫描件临时文件。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "K12NativeScan") {
      let channel = FlutterMethodChannel(
        name: "k12/native_scan", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "enhanceFile",
          let args = call.arguments as? [String: Any],
          let path = args["path"] as? String, !path.isEmpty
        else {
          result(FlutterMethodNotImplemented)
          return
        }
        NativeScanEnhancer.enhanceFile(
          path: path,
          blackWhite: args["blackWhite"] as? Bool ?? false,
          manualQuad: NativeScanEnhancer.toDoubles(args["manualQuad"]),
          frameAspect: (args["frameAspect"] as? NSNumber)?.doubleValue,
          visionQuad: NativeScanEnhancer.toDoubles(args["visionQuad"])
        ) { outPath in
          result(outPath)
        }
      }
    }
  }
}

/// 成片矫正增强：完全在 iOS 本地用苹果 Vision + Core Image 完成。
/// 不联网；找不到纸张四角时仍做提白增强，不会把照片弄丢。
private enum NativeScanEnhancer {
  private static let queue = DispatchQueue(label: "k12.native.scan", qos: .userInitiated)
  private static let ciContext = CIContext(options: [.cacheIntermediates: false])
  private static let maxLongSide: CGFloat = 2400

  /// MethodChannel 里的数字数组可能桥接成 [Double] 或 [NSNumber]，统一转一下。
  static func toDoubles(_ value: Any?) -> [Double]? {
    if let arr = value as? [Double] {
      return arr
    }
    if let arr = value as? [NSNumber] {
      return arr.map { $0.doubleValue }
    }
    return nil
  }

  static func enhanceFile(
    path: String,
    blackWhite: Bool,
    manualQuad: [Double]?,
    frameAspect: Double?,
    visionQuad: [Double]?,
    completion: @escaping (String?) -> Void
  ) {
    queue.async {
      var outPath: String?
      autoreleasepool {
        outPath = process(
          path: path,
          blackWhite: blackWhite,
          manualQuad: manualQuad,
          frameAspect: frameAspect,
          visionQuad: visionQuad
        )
      }
      DispatchQueue.main.async { completion(outPath) }
    }
  }

  private static func process(
    path: String,
    blackWhite: Bool,
    manualQuad: [Double]?,
    frameAspect: Double?,
    visionQuad: [Double]?
  ) -> String? {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      return nil
    }
    var orientation: CGImagePropertyOrientation = .up
    if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
      let raw = props[kCGImagePropertyOrientation as String] as? NSNumber,
      let parsed = CGImagePropertyOrientation(rawValue: raw.uint32Value)
    {
      orientation = parsed
    }

    // 1. 四角：相机里手动拖过的优先（比例一致才用），否则用 Vision 检测。
    var quad: [Double]?
    if let manual = manualQuad, manual.count == 8, let aspect = frameAspect, aspect > 0 {
      let imageAspect = Double(cgImage.width) / Double(cgImage.height)
      let uprightAspect = orientationSwapsAxes(orientation) ? 1.0 / imageAspect : imageAspect
      if abs(uprightAspect / aspect - 1.0) <= 0.04 {
        quad = manual
      }
    }
    if quad == nil, let passed = visionQuad, passed.count == 8 {
      quad = passed
    }
    if quad == nil {
      quad = VisionDocQuadDetector.detect(cgImage: cgImage, orientation: orientation)
    }

    // 2. 按 EXIF 方向摆正，坐标原点挪到 (0,0)。
    var image = CIImage(cgImage: cgImage).oriented(
      forExifOrientation: Int32(orientation.rawValue))
    var extent = image.extent
    if extent.origin != .zero {
      image = image.transformed(
        by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
      extent = image.extent
    }

    // 3. 透视拉正（Core Image 坐标原点在左下，所以 y 要翻转）。
    if let q = quad, q.count == 8 {
      func point(_ i: Int) -> CGPoint {
        let nx = min(max(q[i * 2], 0.0), 1.0)
        let ny = min(max(q[i * 2 + 1], 0.0), 1.0)
        return CGPoint(x: nx * extent.width, y: (1.0 - ny) * extent.height)
      }
      let tl = point(0), tr = point(1), br = point(2), bl = point(3)
      if let filter = CIFilter(name: "CIPerspectiveCorrection") {
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: tl.x, y: tl.y), forKey: "inputTopLeft")
        filter.setValue(CIVector(x: tr.x, y: tr.y), forKey: "inputTopRight")
        filter.setValue(CIVector(x: br.x, y: br.y), forKey: "inputBottomRight")
        filter.setValue(CIVector(x: bl.x, y: bl.y), forKey: "inputBottomLeft")
        if let out = filter.outputImage {
          let outExtent = out.extent
          if outExtent.width > 32, outExtent.height > 32 {
            image = out.transformed(
              by: CGAffineTransform(translationX: -outExtent.minX, y: -outExtent.minY))
            extent = image.extent
          }
        }
      }
      // 纸边常带一条桌面/阴影，四边各往里收一点。
      let inset = extent.insetBy(
        dx: max(2, extent.width * 0.012), dy: max(2, extent.height * 0.012))
      if inset.width > 32, inset.height > 32 {
        image = image.cropped(to: inset)
        let cropped = image.extent
        if cropped.origin != .zero {
          image = image.transformed(
            by: CGAffineTransform(translationX: -cropped.minX, y: -cropped.minY))
        }
        extent = image.extent
      }
    }

    // 4. 控制在 2400 长边以内，保留试卷小字细节也不至于占太多内存。
    let longSide = max(extent.width, extent.height)
    if longSide > maxLongSide {
      let scale = maxLongSide / longSide
      image = image.applyingFilter(
        "CILanczosScaleTransform",
        parameters: [
          kCIInputScaleKey: scale,
          kCIInputAspectRatioKey: 1.0,
        ])
      let scaled = image.extent
      if scaled.origin != .zero {
        image = image.transformed(
          by: CGAffineTransform(translationX: -scaled.minX, y: -scaled.minY))
      }
      extent = image.extent
    }

    // 5. 扫描件增强：去阴影提白、拉对比、压纸纹、锐化文字边缘。
    if blackWhite {
      image = image.applyingFilter(
        "CIColorControls",
        parameters: [
          kCIInputSaturationKey: 0.0,
          kCIInputBrightnessKey: 0.0,
          kCIInputContrastKey: 1.0,
        ])
      image = image.applyingFilter(
        "CIHighlightShadowAdjust",
        parameters: [
          "inputShadowAmount": 0.55,
          "inputHighlightAmount": 0.72,
          "inputRadius": 4.0,
        ])
      image = image.applyingFilter(
        "CIToneCurve",
        parameters: [
          "inputPoint0": CIVector(x: 0.0, y: 0.0),
          "inputPoint1": CIVector(x: 0.28, y: 0.09),
          "inputPoint2": CIVector(x: 0.50, y: 0.48),
          "inputPoint3": CIVector(x: 0.76, y: 0.93),
          "inputPoint4": CIVector(x: 1.0, y: 1.0),
        ])
      image = image.applyingFilter(
        "CIUnsharpMask",
        parameters: [
          kCIInputRadiusKey: 1.4,
          kCIInputIntensityKey: 0.45,
        ])
      image = image.applyingFilter(
        "CIColorControls",
        parameters: [
          kCIInputSaturationKey: 0.0,
          kCIInputContrastKey: 1.08,
          kCIInputBrightnessKey: 0.02,
        ])
    } else {
      image = image.applyingFilter(
        "CIHighlightShadowAdjust",
        parameters: [
          "inputShadowAmount": 0.45,
          "inputHighlightAmount": 0.90,
          "inputRadius": 4.0,
        ])
      image = image.applyingFilter(
        "CIToneCurve",
        parameters: [
          "inputPoint0": CIVector(x: 0.0, y: 0.0),
          "inputPoint1": CIVector(x: 0.22, y: 0.18),
          "inputPoint2": CIVector(x: 0.50, y: 0.53),
          "inputPoint3": CIVector(x: 0.78, y: 0.90),
          "inputPoint4": CIVector(x: 1.0, y: 1.0),
        ])
      image = image.applyingFilter(
        "CIColorControls",
        parameters: [
          kCIInputSaturationKey: 1.08,
          kCIInputContrastKey: 1.12,
          kCIInputBrightnessKey: 0.03,
        ])
      image = image.applyingFilter(
        "CIUnsharpMask",
        parameters: [
          kCIInputRadiusKey: 1.6,
          kCIInputIntensityKey: 0.55,
        ])
    }

    // 6. 渲染并写临时文件，由 Dart 侧拷进材料库。
    guard let outCG = ciContext.createCGImage(image, from: extent) else {
      return nil
    }
    let ext = blackWhite ? "png" : "jpg"
    let outURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("k12_scan_\(UUID().uuidString).\(ext)")
    guard let dest = CGImageDestinationCreateWithURL(
      outURL as CFURL,
      (blackWhite ? UTType.png.identifier : UTType.jpeg.identifier) as CFString,
      1,
      nil
    ) else {
      return nil
    }
    var props: [String: Any] = [:]
    if !blackWhite {
      props[kCGImageDestinationLossyCompressionQuality as String] = 0.95
    }
    CGImageDestinationAddImage(dest, outCG, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      try? FileManager.default.removeItem(at: outURL)
      return nil
    }
    return outURL.path
  }

  private static func orientationSwapsAxes(_ orientation: CGImagePropertyOrientation) -> Bool {
    switch orientation {
    case .left, .leftMirrored, .right, .rightMirrored:
      return true
    default:
      return false
    }
  }
}

/// 用 Vision 在相机帧或照片里找文档四角，返回归一化 [x0,y0,...,x3,y3]（左上角原点）。
/// 找不到/失败返回 nil，由 Dart 侧决定是否用纯 Dart 算法兜底。
private enum VisionDocQuadDetector {
  private static let queue = DispatchQueue(label: "k12.vision.docquad", qos: .userInitiated)

  static func detectFrame(
    bgra: Data,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    completion: @escaping ([Double]?) -> Void
  ) {
    queue.async {
      var found: [Double]?
      autoreleasepool {
        if width >= 32, height >= 32, bytesPerRow >= width * 4,
          bgra.count >= bytesPerRow * height,
          let provider = CGDataProvider(data: bgra as CFData)
        {
          let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)
            .union(CGBitmapInfo.byteOrder32Little)
          if let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
          ) {
            found = detect(cgImage: cgImage, orientation: .up)
          }
        }
      }
      DispatchQueue.main.async { completion(found) }
    }
  }

  static func detectFile(path: String, completion: @escaping ([Double]?) -> Void) {
    queue.async {
      var found: [Double]?
      autoreleasepool {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
          return
        }
        var orientation: CGImagePropertyOrientation = .up
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
          let raw = props[kCGImagePropertyOrientation as String] as? NSNumber,
          let parsed = CGImagePropertyOrientation(rawValue: raw.uint32Value)
        {
          orientation = parsed
        }
        found = detect(cgImage: cgImage, orientation: orientation)
      }
      DispatchQueue.main.async { completion(found) }
    }
  }

  static func detect(
    cgImage: CGImage,
    orientation: CGImagePropertyOrientation
  ) -> [Double]? {
    if #available(iOS 15.0, *) {
      let request = VNDetectDocumentSegmentationRequest()
      let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
      do {
        try handler.perform([request])
        if let quad = bestQuad(request.results ?? []) {
          return quad
        }
      } catch {
        // 失败时继续试传统矩形检测
      }
    }
    let request = VNDetectRectanglesRequest()
    request.minimumConfidence = 0.4
    request.minimumAspectRatio = 0.1
    request.maximumAspectRatio = 1.0
    request.minimumSize = 0.12
    request.quadratureTolerance = 30
    request.maximumObservations = 5
    let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
    do {
      try handler.perform([request])
      return bestQuad(request.results ?? [])
    } catch {
      return nil
    }
  }

  private static func bestQuad(_ observations: [VNRectangleObservation]) -> [Double]? {
    var best: [Double]?
    var bestScore: CGFloat = -1
    for obs in observations {
      let raw = [obs.topLeft, obs.topRight, obs.bottomRight, obs.bottomLeft]
      var pts: [CGPoint] = []
      var valid = true
      for p in raw {
        let x = p.x
        let y = 1 - p.y  // Vision 原点在左下，转成左上
        if !x.isFinite || !y.isFinite || x < -0.05 || x > 1.05 || y < -0.05 || y > 1.05 {
          valid = false
          break
        }
        pts.append(CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1)))
      }
      if !valid { continue }
      let area = abs(polygonArea(pts))
      if area < 0.04 || area > 0.985 { continue }
      if !isConvex(pts) { continue }
      let score = area * CGFloat(max(obs.confidence, 0.05))
      if score > bestScore {
        bestScore = score
        var out: [Double] = []
        out.reserveCapacity(8)
        for p in pts {
          out.append(Double(p.x))
          out.append(Double(p.y))
        }
        best = out
      }
    }
    return best
  }

  private static func polygonArea(_ pts: [CGPoint]) -> CGFloat {
    var sum: CGFloat = 0
    for i in 0..<pts.count {
      let a = pts[i]
      let b = pts[(i + 1) % pts.count]
      sum += a.x * b.y - b.x * a.y
    }
    return sum * 0.5
  }

  private static func isConvex(_ pts: [CGPoint]) -> Bool {
    var sign: CGFloat = 0
    for i in 0..<pts.count {
      let a = pts[i]
      let b = pts[(i + 1) % pts.count]
      let c = pts[(i + 2) % pts.count]
      let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
      if abs(cross) < 1e-6 { return false }
      if sign == 0 {
        sign = cross > 0 ? 1 : -1
      } else if (cross > 0 ? 1 : -1) != sign {
        return false
      }
    }
    return true
  }
}