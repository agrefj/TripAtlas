import ImageIO
import UIKit

/// Снимок карты в сжатом виде и прямоугольник, который он покрывает (в Меркаторе).
/// Распакованный снимок занимает до 16 МБ, а в итогах года их бывает почти два десятка,
/// поэтому в памяти держим JPEG, а распаковываем только нужные кадру (`MapLayerCache`).
struct MapLayer: Sendable {
    let data: Data
    let rect: CGRect
}

/// Подготовка картинок к покадровой отрисовке. Всё приводится к sRGB, 8 бит:
/// иначе Core Graphics пересчитывает цвета (P3, HDR) заново в каждом кадре.
enum FlyoverImages {
    /// Лёгкое затемнение карты, чтобы зоны и подписи читались. Вносится сразу в снимок.
    static let mapDimming: CGFloat = 0.12

    /// Карта из одного или нескольких снимков. Место каждого — в долях карты; следующий ложится поверх предыдущего.
    /// `filled` — какую долю высоты они занимают: остальное за полюсами.
    static func encodeMap(_ parts: [(image: UIImage, place: CGRect)], filled: ClosedRange<CGFloat>, pixelSize: CGSize) -> Data? {
        let rect = CGRect(origin: .zero, size: pixelSize)
        return UIGraphicsImageRenderer(size: pixelSize, format: format(opaque: true))
            .jpegData(withCompressionQuality: 0.9) { context in
                for (image, place) in parts {
                    image.draw(in: CGRect(x: place.minX * rect.width, y: place.minY * rect.height,
                                          width: place.width * rect.width, height: place.height * rect.height))
                }
                extendPastPoles(filled, in: context)
                UIColor.black.withAlphaComponent(mapDimming).setFill()
                UIRectFillUsingBlendMode(rect, .normal)
            }
    }

    /// За полюсами карты нет. Продолжаем её крайние цвета — океан сверху, лёд снизу, — иначе в кадре чёрные полосы.
    private static func extendPastPoles(_ filled: ClosedRange<CGFloat>, in context: UIGraphicsImageRendererContext) {
        let size = context.format.bounds.size
        // Крайние строки снимки закрывают не полностью, поэтому берём чуть глубже.
        let top = (filled.lowerBound * size.height).rounded(.up) + 2, bottom = (filled.upperBound * size.height).rounded(.down) - 2
        guard filled != 0...1, bottom > top, let map = context.currentImage.cgImage else { return }
        func stretch(row: CGFloat, to area: CGRect) {
            guard let line = map.cropping(to: CGRect(x: 0, y: row, width: size.width, height: 1)) else { return }
            // Строка, сжатая до нескольких пикселей, растягивается плавно, без вертикальных полос.
            let few = CGRect(x: 0, y: 0, width: 12, height: 1)
            UIGraphicsImageRenderer(size: few.size, format: format(opaque: true))
                .image { _ in UIImage(cgImage: line).draw(in: few) }
                .draw(in: area)
        }
        if filled.lowerBound > 0 { stretch(row: top, to: CGRect(x: 0, y: 0, width: size.width, height: top)) }
        if filled.upperBound < 1 { stretch(row: bottom - 1, to: CGRect(x: 0, y: bottom, width: size.width, height: size.height - bottom)) }
    }

    /// Распаковывает снимок в формат видеобуфера.
    static func decodeMap(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage().map { UIImage(cgImage: $0) }
    }

    /// Квадратная копия фото для полароида. PhotoKit может вернуть картинку заметно больше, чем просили.
    static func square(_ image: UIImage, side: CGFloat) -> UIImage {
        guard image.size.width > 0, image.size.height > 0 else { return image }
        let k = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * k, height: image.size.height * k)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format(opaque: true)).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                  width: size.width, height: size.height))
        }
    }

    static func format(opaque: Bool, scale: CGFloat = 1) -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        format.preferredRange = .standard
        return format
    }
}

/// Распакованные снимки карты: только последние использованные. Кадры идут по порядку,
/// поэтому одновременно нужны обзор и пара детальных снимков.
final class MapLayerCache: @unchecked Sendable {
    private let layers: [MapLayer]
    private let capacity: Int
    private let lock = NSLock()
    private var images: [Int: UIImage] = [:]
    /// От давно использованных к свежим.
    private var recent: [Int] = []

    init(layers: [MapLayer], capacity: Int = 4) {
        self.layers = layers
        self.capacity = capacity
    }

    /// Соседние кадры рисуются параллельно: под замком снимок распаковывается один раз.
    func image(_ index: Int) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        recent.removeAll { $0 == index }
        recent.append(index)
        if let image = images[index] { return image }
        while images.count >= capacity, let oldest = recent.first(where: { images[$0] != nil }) {
            images[oldest] = nil
            recent.removeAll { $0 == oldest }
        }
        let image = FlyoverImages.decodeMap(layers[index].data)
        images[index] = image
        return image
    }
}

/// Готовый кусочек кадра: надпись, полароид, метка. `rect` — относительно точки привязки.
final class FlyoverSprite {
    let image: UIImage
    let rect: CGRect
    /// Размер содержимого без полей под тень.
    let contentSize: CGSize

    init(image: UIImage, rect: CGRect, contentSize: CGSize) {
        self.image = image
        self.rect = rect
        self.contentSize = contentSize
    }
}

/// Кэш спрайтов и подобранных шрифтов. `NSCache` потокобезопасен и сам освобождает память.
final class FlyoverSpriteCache: @unchecked Sendable {
    private let sprites = NSCache<NSString, FlyoverSprite>()
    private let fonts = NSCache<NSString, UIFont>()

    init() { sprites.totalCostLimit = 48 * 1024 * 1024 }

    func sprite(_ key: String, make: () -> FlyoverSprite) -> FlyoverSprite {
        if let cached = sprites.object(forKey: key as NSString) { return cached }
        let sprite = make()
        let pixels = sprite.image.size.width * sprite.image.size.height * sprite.image.scale * sprite.image.scale
        sprites.setObject(sprite, forKey: key as NSString, cost: Int(pixels) * 4)
        return sprite
    }

    func font(_ key: String, make: () -> UIFont) -> UIFont {
        if let cached = fonts.object(forKey: key as NSString) { return cached }
        let font = make()
        fonts.setObject(font, forKey: key as NSString)
        return font
    }
}
