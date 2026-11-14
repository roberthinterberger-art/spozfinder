import Foundation
import ImageIO
import AVFoundation
import PDFKit
import UniformTypeIdentifiers
import CoreMedia

/// Liest typabhängige Zusatzinfos (Bild, Audio/Video, PDF, Text).
enum MediaInfo {
    static func load(_ url: URL, type: UTType?, size: Int64, isDirectory: Bool) async -> [(String, String)] {
        guard !isDirectory, let type else { return [] }
        if type.conforms(to: .image) {
            return await Task.detached(priority: .utility) { image(url) }.value
        }
        if type.conforms(to: .audiovisualContent) {
            return await audiovisual(url)
        }
        if type.conforms(to: .pdf) {
            return await Task.detached(priority: .utility) { pdf(url) }.value
        }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode), size < 5_000_000 {
            return await Task.detached(priority: .utility) { text(url) }.value
        }
        return []
    }

    static func image(_ url: URL) -> [(String, String)] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return [] }
        var rows: [(String, String)] = []
        if let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            rows.append(("Maße", "\(w) × \(h) px"))
            let mp = Double(w * h) / 1_000_000
            if mp >= 0.1 { rows.append(("Megapixel", String(format: "%.1f MP", mp))) }
        }
        if let dpi = props[kCGImagePropertyDPIWidth] as? Double { rows.append(("Auflösung", "\(Int(dpi)) dpi")) }
        if let model = props[kCGImagePropertyColorModel] as? String { rows.append(("Farbmodell", model)) }
        if let profile = props[kCGImagePropertyProfileName] as? String { rows.append(("Farbprofil", profile)) }
        if let depth = props[kCGImagePropertyDepth] as? Int { rows.append(("Farbtiefe", "\(depth) Bit")) }
        if let alpha = props[kCGImagePropertyHasAlpha] as? Bool { rows.append(("Alpha", alpha ? "Ja" : "Nein")) }
        let count = CGImageSourceGetCount(src)
        if count > 1 { rows.append(("Bilder", "\(count)")) }

        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let make = tiff?[kCGImagePropertyTIFFMake] as? String
        let model = tiff?[kCGImagePropertyTIFFModel] as? String
        if make != nil || model != nil {
            rows.append(("Kamera", [make, model].compactMap { $0 }.joined(separator: " ")))
        }
        if let lens = exif?[kCGImagePropertyExifLensModel] as? String { rows.append(("Objektiv", lens)) }
        if let date = exif?[kCGImagePropertyExifDateTimeOriginal] as? String { rows.append(("Aufnahme", date)) }
        if let t = exif?[kCGImagePropertyExifExposureTime] as? Double, t > 0 {
            rows.append(("Belichtung", t < 1 ? "1/\(Int((1 / t).rounded())) s" : String(format: "%.1f s", t)))
        }
        if let f = exif?[kCGImagePropertyExifFNumber] as? Double { rows.append(("Blende", String(format: "f/%.1f", f))) }
        if let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { rows.append(("ISO", "\(iso)")) }
        if let fl = exif?[kCGImagePropertyExifFocalLength] as? Double { rows.append(("Brennweite", String(format: "%.0f mm", fl))) }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            let ns = gps[kCGImagePropertyGPSLatitudeRef] as? String ?? "N"
            let ew = gps[kCGImagePropertyGPSLongitudeRef] as? String ?? "E"
            rows.append(("GPS", String(format: "%.5f° %@, %.5f° %@", lat, ns, lon, ew)))
        }
        return rows
    }

    static func audiovisual(_ url: URL) async -> [(String, String)] {
        let asset = AVURLAsset(url: url)
        var rows: [(String, String)] = []
        if let d = try? await asset.load(.duration), d.isNumeric {
            rows.append(("Dauer", formatDuration(d.seconds)))
        }
        if let video = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await video.load(.naturalSize) {
                rows.append(("Auflösung", "\(Int(abs(size.width))) × \(Int(abs(size.height)))"))
            }
            if let fps = try? await video.load(.nominalFrameRate), fps > 0 {
                rows.append(("Bildrate", String(format: "%.2f fps", fps)))
            }
            if let descs = try? await video.load(.formatDescriptions), let d = descs.first {
                rows.append(("Video-Codec", fourCC(CMFormatDescriptionGetMediaSubType(d))))
            }
            if let rate = try? await video.load(.estimatedDataRate), rate > 0 {
                rows.append(("Video-Bitrate", "\(Int(rate / 1000)) kbit/s"))
            }
        }
        if let audio = try? await asset.loadTracks(withMediaType: .audio).first {
            if let descs = try? await audio.load(.formatDescriptions), let d = descs.first {
                rows.append(("Audio-Codec", fourCC(CMFormatDescriptionGetMediaSubType(d))))
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                    rows.append(("Abtastrate", "\(Int(asbd.mSampleRate)) Hz"))
                    rows.append(("Kanäle", "\(asbd.mChannelsPerFrame)"))
                }
            }
            if let rate = try? await audio.load(.estimatedDataRate), rate > 0 {
                rows.append(("Audio-Bitrate", "\(Int(rate / 1000)) kbit/s"))
            }
        }
        if let meta = try? await asset.load(.commonMetadata) {
            for (key, label) in [(AVMetadataKey.commonKeyTitle, "Titel"), (.commonKeyArtist, "Künstler"), (.commonKeyAlbumName, "Album")] {
                if let item = AVMetadataItem.metadataItems(from: meta, withKey: key, keySpace: .common).first,
                   let s = try? await item.load(.stringValue) {
                    rows.append((label, s))
                }
            }
        }
        return rows
    }

    static func pdf(_ url: URL) -> [(String, String)] {
        guard let doc = PDFDocument(url: url) else { return [] }
        var rows: [(String, String)] = [("Seiten", "\(doc.pageCount)")]
        let attrs = doc.documentAttributes ?? [:]
        if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String, !t.isEmpty { rows.append(("Titel", t)) }
        if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String, !a.isEmpty { rows.append(("Autor", a)) }
        if let c = attrs[PDFDocumentAttribute.creatorAttribute] as? String, !c.isEmpty { rows.append(("Erstellt mit", c)) }
        if let page = doc.page(at: 0) {
            let b = page.bounds(for: .mediaBox)
            rows.append(("Format", String(format: "%.0f × %.0f mm", b.width / 72 * 25.4, b.height / 72 * 25.4)))
        }
        if doc.isEncrypted { rows.append(("Verschlüsselt", "Ja")) }
        return rows
    }

    static func text(_ url: URL) -> [(String, String)] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        var enc = String.Encoding.utf8
        var str = String(data: data, encoding: .utf8)
        if str == nil { str = String(data: data, encoding: .isoLatin1); enc = .isoLatin1 }
        guard let s = str else { return [] }
        var lines = 0
        s.enumerateLines { _, _ in lines += 1 }
        let words = s.split { $0.isWhitespace || $0.isNewline }.count
        let lineEnd = s.contains("\r\n") ? "CRLF (Windows)" : (s.contains("\r") ? "CR" : "LF (Unix)")
        return [
            ("Zeilen", lines.formatted()),
            ("Wörter", words.formatted()),
            ("Zeichen", s.count.formatted()),
            ("Kodierung", enc == .utf8 ? "UTF-8" : "ISO Latin 1"),
            ("Zeilenende", lineEnd),
        ]
    }

    static func formatDuration(_ s: Double) -> String {
        let t = Int(s.rounded())
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
        let s = String(chars).trimmingCharacters(in: .whitespaces)
        let names = ["avc1": "H.264", "hvc1": "HEVC (H.265)", "hev1": "HEVC (H.265)", "aac ": "AAC", "mp4a": "AAC",
                     ".mp3": "MP3", "ap4h": "ProRes 4444", "apcn": "ProRes 422", "apch": "ProRes 422 HQ",
                     "lpcm": "PCM", "alac": "Apple Lossless", "av01": "AV1", "vp09": "VP9", "jpeg": "Motion JPEG"]
        return names[String(chars)].map { "\($0) (\(s))" } ?? s
    }
}
