import Flutter
import ImageIO
import UIKit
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

  private static func detect(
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