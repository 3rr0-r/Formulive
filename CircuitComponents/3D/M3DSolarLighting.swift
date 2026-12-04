import Foundation
import RealityKit
import UIKit
import simd

nonisolated struct M3DGeographicManifest: Decodable, Sendable {
    let originLonLat: [Double]
}

nonisolated struct M3DSolarLocation: Sendable, Equatable {
    let longitude: Double
    let latitude: Double
    init(originLonLat: [Double]) throws {
        guard originLonLat.count == 2, originLonLat.allSatisfy(\.isFinite),
              (-180...180).contains(originLonLat[0]), (-90...90).contains(originLonLat[1]) else {
            throw URLError(.cannotParseResponse)
        }
        longitude = originLonLat[0]; latitude = originLonLat[1]
    }
}

nonisolated struct M3DSolarPosition: Sendable {
    let altitudeDegrees: Double
    let azimuthDegrees: Double // clockwise from geographic north
    let east: Double
    let north: Double
    let up: Double
    let equationOfTimeMinutes: Double

    static func solarNoon(on date: Date, location: M3DSolarLocation) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.startOfDay(for: date)
        var result = day.addingTimeInterval(12 * 3600)
        for _ in 0..<3 {
            let equation = calculate(at: result, location: location).equationOfTimeMinutes
            var minutes = (720 - 4 * location.longitude - equation).truncatingRemainder(dividingBy: 1440)
            if minutes < 0 { minutes += 1440 }
            result = day.addingTimeInterval(minutes * 60)
        }
        return result
    }

    // NOAA/Meeus equations. Date is an absolute UTC instant: no phone timezone,
    // DST table, circuit aliases, GPS permission, or weather API is involved.
    // Geometric solar direction; refraction/solar-disc penumbra are not modelled.
    static func calculate(at date: Date, location: M3DSolarLocation) -> Self {
        let radians = Double.pi / 180
        func wrap(_ x: Double, _ period: Double) -> Double {
            let value = x.truncatingRemainder(dividingBy: period)
            return value < 0 ? value + period : value
        }
        let jd = date.timeIntervalSince1970 / 86400 + 2440587.5
        let t = (jd - 2451545) / 36525
        let l = wrap(280.46646 + t * (36000.76983 + 0.0003032 * t), 360) * radians
        let m = (357.52911 + t * (35999.05029 - 0.0001537 * t)) * radians
        let e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        let center = sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t))
            + sin(2*m) * (0.019993 - 0.000101 * t) + sin(3*m) * 0.000289
        let omega = (125.04 - 1934.136 * t) * radians
        let apparentLongitude = l + (center - 0.00569 - 0.00478 * sin(omega)) * radians
        let seconds = 21.448 - t * (46.815 + t * (0.00059 - 0.001813 * t))
        let obliquity = (23 + (26 + seconds / 60) / 60 + 0.00256 * cos(omega)) * radians
        let declination = asin(sin(obliquity) * sin(apparentLongitude))
        let y = pow(tan(obliquity / 2), 2)
        let equation = 4 / radians * (y * sin(2*l) - 2*e*sin(m)
            + 4*e*y*sin(m)*cos(2*l) - 0.5*y*y*sin(4*l) - 1.25*e*e*sin(2*m))
        let utcMinutes = wrap(date.timeIntervalSince1970, 86400) / 60
        let solarMinutes = wrap(utcMinutes + equation + 4 * location.longitude, 1440)
        let hourAngle = (solarMinutes / 4 - 180) * radians
        let latitude = location.latitude * radians
        let east = -cos(declination) * sin(hourAngle)
        let north = cos(latitude)*sin(declination) - sin(latitude)*cos(declination)*cos(hourAngle)
        let up = sin(latitude)*sin(declination) + cos(latitude)*cos(declination)*cos(hourAngle)
        return Self(altitudeDegrees: asin(min(1, max(-1, up))) / radians,
                    azimuthDegrees: wrap(atan2(east, north) / radians, 360),
                    east: east, north: north, up: up, equationOfTimeMinutes: equation)
    }
}

@MainActor
enum M3DSolarMaterials {
    static func surface(color: UIColor = .white, texture: TextureResource? = nil,
                        opacity: Float = 1, solar: Bool) -> any RealityKit.Material {
        if solar {
            var material = PhysicallyBasedMaterial()
            material.baseColor = .init(tint: color, texture: texture.map { MaterialParameters.Texture($0) })
            // These are dark cartographic colours, not a glossy photographic
            // surface. No emissive map: the sky supplies diffuse fill and the
            // directional sun supplies daylight and cast shadows.
            material.emissiveIntensity = 0
            material.roughness = .init(floatLiteral: 1)
            material.specular = .init(floatLiteral: 0)
            material.clearcoat = .init(floatLiteral: 0)
            material.metallic = .init(floatLiteral: 0)
            if opacity < 1 { material.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
            return material
        }
        var material = UnlitMaterial(color: color, applyPostProcessToneMap: false)
        if let texture { material.color = .init(tint: color, texture: .init(texture)) }
        if opacity < 1 { material.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        return material
    }

    nonisolated static func normals(positions: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        var result = Array(repeating: SIMD3<Float>.zero, count: positions.count)
        for k in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[k]), b = Int(indices[k+1]), c = Int(indices[k+2])
            let normal = simd_cross(positions[b]-positions[a], positions[c]-positions[a])
            result[a] += normal; result[b] += normal; result[c] += normal
        }
        return result.map { simd_length_squared($0) > 0.00000001 ? simd_normalize($0) : SIMD3(0,1,0) }
    }
}


/// An explicit, neutral sky with actual image data. Generated once and shared;
/// never downloaded and never rebuilt when the slider moves.
@MainActor
enum M3DSolarSky {
    private static var pending: Task<EnvironmentResource, Error>?

    static func resource() async throws -> EnvironmentResource {
        if let pending { return try await pending.value }
        let task = Task { @MainActor () async throws -> EnvironmentResource in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: 128, height: 64,
                    bitsPerComponent: 8, bytesPerRow: 128 * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw URLError(.cannotCreateFile)
            }
            // A smooth upper hemisphere; no bright disk and no second sun.
            // The directional light is solely responsible for cast shadows.
            for row in 0..<64 {
                let sky = 0.12 + 0.24 * Double(row) / 63
                context.setFillColor(CGColor(gray: sky, alpha: 1))
                context.fill(CGRect(x: 0, y: CGFloat(row), width: 128, height: 1))
            }
            guard let image = context.makeImage() else { throw URLError(.cannotDecodeContentData) }
            return try await EnvironmentResource(equirectangular: image,
                withName: "formulive-neutral-sky-v4")
        }
        pending = task
        do { return try await task.value }
        catch { pending = nil; throw error }
    }
}

nonisolated struct M3DSolarIllumination {
    let sunLux: Float
    let skyExponent: Float

    init(up: Double) {
        let height = max(0, min(1, up))
        // Direct normal illumination (lux). Surface incidence is already
        // applied by RealityKit; do not multiply a second time by sin(altitude).
        sunLux = Float(32000 * sqrt(height))
        let twilight = max(0, min(1, (up + 0.104528) / 0.446548))
        let smooth = twilight * twilight * (3 - 2 * twilight)
        // Exponent is log2 scale, not a brightness percentage. The map colours are very dark:
        // the sky has to lift whatever faces away from the sun, or it turns black and the
        // brightness of the view changes as it rotates. Night 3, day 4.5.
        skyExponent = Float(3 + 1.5 * smooth)
    }
}


nonisolated enum M3DSolarAtmosphere {
    static func smooth(_ low: Double, _ high: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value-low)/(high-low)))
        return t*t*(3-2*t)
    }
    // NOAA approximation in degrees, for ordinary atmospheric conditions.
    // Refraction changes apparent position, not the underlying replay instant.
    static func apparentAltitude(_ geometric: Double) -> Double {
        guard geometric < 85, geometric > -2 else { return geometric }
        let tangent = tan(geometric * Double.pi/180)
        let seconds: Double
        if geometric > 5 {
            seconds = 58.1/tangent - 0.07/pow(tangent,3) + 0.000086/pow(tangent,5)
        } else if geometric > -0.575 {
            seconds = 1735 + geometric*(-518.2 + geometric*(103.4 + geometric*(-12.79 + geometric*0.711)))
        } else {
            seconds = -20.772/tangent
        }
        return geometric + seconds/3600
    }
    static func streetStrength(altitude: Double) -> Float {
        Float(1-smooth(-3,5,altitude))
    }
}
