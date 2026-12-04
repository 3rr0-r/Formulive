import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverArtwork: View {
    let driver: HomeDriverArchive.Driver
    let portrait: HomeDriverMedia.Portrait?
    let flag: String?

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .bottom) {
                if let flag, let data = Data(base64Encoded: flag), let flagImage = UIImage(data: data) {
                    Image(uiImage: flagImage).resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .opacity(0.52)
                } else {
                    Rectangle().fill(.white.opacity(0.07))
                }
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: size.width, height: size.height, alignment: .bottom)
                        .offset(y: 2)
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: size.height * 0.42, weight: .light))
                        .foregroundStyle(.white.opacity(0.68))
                        .frame(width: size.width, height: size.height)
                }
            }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .white, location: 0.22),
                                       .init(color: .white, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .task(id: portrait?.url) {
            image = nil
            guard let portrait else { return }
            let png = await HomeDriverPortraitCache.shared.imageData(for: portrait, driverID: driver.id)
            if !Task.isCancelled, let png { image = UIImage(data: png) }
        }
    }
}

actor HomeDriverPortraitCache {
    static let shared = HomeDriverPortraitCache()
    private var inFlight: [URL: Task<Data?, Never>] = [:]

    func imageData(for portrait: HomeDriverMedia.Portrait, driverID: String) async -> Data? {
        if let pending = inFlight[portrait.url] { return await pending.value }
        let request = Task.detached(priority: .utility) { await Self.load(portrait, driverID: driverID) }
        inFlight[portrait.url] = request
        let result = await request.value
        inFlight[portrait.url] = nil
        return result
    }

    private static func load(_ portrait: HomeDriverMedia.Portrait, driverID: String) async -> Data? {
        if let local = Bundle.main.url(forResource: driverID, withExtension: "png", subdirectory: "DriverPortraits"),
           let data = try? Data(contentsOf: local) {
            return data
        }
        if let local = Bundle.main.url(forResource: driverID, withExtension: "png"),
           let data = try? Data(contentsOf: local) {
            return data
        }
        let manager = FileManager.default
        let directory = manager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FormuliveDriverPortraits", isDirectory: true)
        let key = SHA256.hash(data: Data(("crop2|" + portrait.url.absoluteString).utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let cache = directory?.appendingPathComponent("\(driverID)-\(key).png")
        if let cache, let data = try? Data(contentsOf: cache) { return data }
        guard let (data, response) = try? await URLSession.shared.data(from: portrait.url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 420
              ] as CFDictionary),
              let cutout = portrait.transparent && hasAlpha(image) ? portraitCrop(image) : isolateSubject(image) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cutout, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let png = output as Data
        if let directory, let cache {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try? png.write(to: cache, options: .atomic)
        }
        return png
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: true
        default: false
        }
    }

    private static func portraitCrop(_ image: CGImage) -> CGImage {
        let side = min(image.width, image.height)
        guard image.height > side * 3 / 2 else { return image }
        let crop = CGRect(x: 0, y: 0, width: image.width, height: side * 5 / 4)
        return image.cropping(to: crop) ?? image
    }

    private static func isolateSubject(_ image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first, observation.allInstances.count == 1,
              let masked = try? observation.generateMaskedImage(
                  ofInstances: observation.allInstances, from: handler, croppedToInstancesExtent: true
              ) else { return nil }
        let result = CIImage(cvPixelBuffer: masked)
        return CIContext().createCGImage(result, from: result.extent)
    }
}
