import AppKit

extension NSImage {
    /// 指定サイズのビットマップへ実際に描き込んだ縮小画像を返す。
    ///
    /// `NSImage(size:flipped:drawingHandler:)` は遅延描画のため元の `.icns`（512/1024px）を
    /// 保持し続ける。キャッシュするアイコンは必ずこちらを通す。
    func rasterizedThumbnail(pointSize: CGFloat, scale: CGFloat = 2) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        let pixels = Int((pointSize * scale).rounded())
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = copy() as? NSImage ?? self
            fallback.size = size
            return fallback
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
        let thumbnail = NSImage(size: size)
        thumbnail.addRepresentation(rep)
        return thumbnail
    }
}
