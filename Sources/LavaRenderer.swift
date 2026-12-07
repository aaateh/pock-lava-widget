//
//  LavaRenderer.swift
//  Lava widget for Pock (Touch Bar) — «Лава-лампа»
//
//  From Uiverse.io by Yaseen549 - https://uiverse.io/Yaseen549/sweet-mayfly-18
//  MIT License, Copyright (c) Yaseen549 (Yaseen)
//
//  Draws one LavaFrame into a CGImage for CALayer.contents. No private
//  API, no CALayer.filters: everything is CGContext + public CIFilter.
//
//  gooey (the source's feGaussianBlur stdDeviation="7" + feColorMatrix
//  "0 0 0 22 -9" on alpha) runs in Core Image — but NOT as a plain alpha
//  row on the coloured fluid: measured on this machine, CIColorMatrix
//  multiplies the UNCLAMPED new alpha (up to ×13) into the colour and
//  clamps afterwards, which bleaches the neon to white. So the threshold
//  is applied to a WHITE mask and the colour is multiplied back in:
//
//    white shapes on TRANSPARENT → CIGaussianBlur(σ)  (blur of coverage)
//    → CIColorMatrix  RGB = A = 22·A − 9             (feColorMatrix alpha row)
//    → CIColorClamp  0…1                             (white with opacity t)
//    → CIMultiplyCompositing × static colour layer   (ONE gradient along X)
//    → CIColorMatrix  hue-rotate, full 3 × 3 matrix  (fluid-colors)
//
//  The mask carries the threshold in its alpha, so the multiply is exact
//  for ANY colour — measured: white at opacity .5 × red = (128,0,26,128)
//  = colour × t with alpha t. That is what lets the fluid take any
//  palette (LavaPalettes): the colour layer is a plain opaque gradient,
//  built once per palette with 1-bit ordered dithering against banding.
//
//  Colour. The source paints every blob with its own gradient and rotates
//  it — measured against the reference that reads as a crooked gradient
//  (colour running across the capsule, turning back and forth along it,
//  pools never reaching the pure colours). Here ONE linear gradient runs
//  along the long axis (palette.bottom at the pool end → palette.top at
//  the far end, stops 10 % / 90 % as in the source, see LavaGradient) and
//  every blob simply takes the colour of its position.
//
//  Feeding Core Image a fresh pixel buffer costs ~1.7 ms per frame on this
//  machine (with or without alpha; CGImage, raw bitmap and IOSurface were
//  measured alike), plus ~0.7 ms for the passes — ~2…4 ms per frame.
//
//  CIGaussianBlur inputRadius is the sigma itself (measured: radius /
//  sigma = 1.00 on both the software and the Metal renderer).
//
//  The capsule itself is static (dark gradient, inner glows, the glass
//  highlight strip, two ::after inset shadows) and pre-rendered; it is
//  rebuilt only when the geometry (`update(config:)`) or the palette
//  (`setPalette(_:)`) changes. Per frame only the mask is redrawn.
//  Everything is clipped to the pill outline: no pixel is ever drawn
//  outside the capsule (no drop shadow, no outer glow).
//

import Foundation
import CoreGraphics
import CoreImage

final class LavaRenderer {

    /// Geometry, backing scale and the gooey settings.
    private(set) var config: LavaConfig
    /// Index into LavaPalettes.all.
    private(set) var paletteIndex: Int

    // Derived from `config`; rebuilt by build().
    private var scale: CGFloat = 0
    /// Capsule size in backing-store pixels (compact 240 × 60 at 2x;
    /// wide 1520 × 60 at 2x).
    private var capsulePixels = CGSize.zero
    /// Whole panel canvas in points, y-up (120 × 30).
    private var canvasRect = CGRect.zero
    /// Capsule inside the panel canvas, points: 2pt margins top/bottom.
    private var capsuleRect = CGRect.zero
    private let radius: CGFloat = 13
    /// Border of the source vial: 2 CSS px of an 80 px wide vial → ~0.7pt.
    private let borderWidth: CGFloat = 0.75

    private let ciContext: CIContext
    // Reused CIFilters: re-wired on every frame (a filter graph must be
    // rebuilt when an input image changes — an output CIImage is a value).
    private let blurFilter = CIFilter(name: "CIGaussianBlur")!
    private let thresholdFilter = CIFilter(name: "CIColorMatrix")!
    private let clampFilter = CIFilter(name: "CIColorClamp")!
    private let multiplyFilter = CIFilter(name: "CIMultiplyCompositing")!
    private let hueFilter = CIFilter(name: "CIColorMatrix")!

    // Pre-rendered layers (rebuilt by build() / buildColourLayers()).
    private var baseImage: CGImage!
    private var darkInsetImage: CGImage!
    private var lightInsetImage: CGImage!
    /// Inverted capsule (everything outside the pill): drawn through a
    /// CG shadow it yields the inset shadows / inner glows.
    private var frameImage: CGImage!
    private var gradientImage: CGImage!
    private let frameMargin: CGFloat = 20

    // Reused drawing surfaces.
    private var maskContext: CGContext!
    private var canvasContext: CGContext!

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: - Init / rebuild

    init(config: LavaConfig = LavaConfig(), paletteIndex: Int = 0) {
        self.config = config
        self.paletteIndex = LavaPalettes.normalized(paletteIndex)
        // Software Core Image renderer: no Metal/GPU dependency inside the
        // host app; measured only ~0.7–1 ms per frame slower than Metal on
        // this tiny canvas. Working space = sRGB: the whole chain (blur,
        // threshold, colour multiply, hue-rotate) is evaluated where
        // browsers evaluate CSS filters, so the numbers of the source port
        // 1:1 (and it is 3–4× faster here than a linear working space).
        ciContext = CIContext(options: [
            .useSoftwareRenderer: true,
            .workingColorSpace: LavaRenderer.sRGB,
            .outputColorSpace: LavaRenderer.sRGB,
        ])
        build()
    }

    /// The palette in use.
    var palette: LavaPalette { LavaPalettes.palette(at: paletteIndex) }

    /// Panel size in points (the widget view's frame).
    var panelSize: CGSize { canvasRect.size }

    /// New settings. Only a changed capsule size or backing scale rebuilds
    /// the pre-rendered layers; everything else (timing) is just stored.
    func update(config: LavaConfig) {
        let geometryChanged = config.capsuleSize != self.config.capsuleSize || config.renderScale != self.config.renderScale
        self.config = config
        if geometryChanged { build() }
    }

    /// Switches the palette; the gradient and the capsule's tinted accents
    /// are rebuilt (a few milliseconds, done once per tap).
    func setPalette(_ index: Int) {
        let index = LavaPalettes.normalized(index)
        guard index != paletteIndex else { return }
        paletteIndex = index
        buildColourLayers()
    }

    private func build() {
        scale = config.renderScale
        capsulePixels = CGSize(width: config.capsuleSize.width * scale, height: config.capsuleSize.height * scale)
        canvasRect = CGRect(x: 0, y: 0, width: config.capsuleSize.width, height: config.panelHeight)
        capsuleRect = CGRect(x: 0, y: (config.panelHeight - config.capsuleSize.height) / 2,
                             width: config.capsuleSize.width, height: config.capsuleSize.height)
        let canvasPixels = CGSize(width: canvasRect.width * scale, height: canvasRect.height * scale)
        frameImage = makeFrameImage(capsuleRect: capsuleRect, margin: frameMargin)
        darkInsetImage = makeInsetImage(offsetPx: CGSize(width: 3, height: -3), blurPx: 8, colour: LavaRenderer.colour(0, 0, 0, 0.55))
        lightInsetImage = makeInsetImage(offsetPx: CGSize(width: -3, height: 3), blurPx: 8, colour: LavaRenderer.colour(1, 1, 1, 0.10))
        maskContext = LavaRenderer.makeContext(size: capsulePixels, opaque: false)!
        canvasContext = LavaRenderer.makeContext(size: canvasPixels, opaque: false)!
        canvasContext.scaleBy(x: scale, y: scale)   // points from here on
        buildColourLayers()
    }

    /// Everything that depends on the palette colours.
    private func buildColourLayers() {
        let palette = self.palette
        gradientImage = makeGradientImage(palette: palette)
        baseImage = makeBaseImage(palette: palette)
    }

    // MARK: - Public rendering

    /// Complete widget frame: the capsule on a transparent panel.
    func render(_ frame: LavaFrame) -> CGImage {
        let fluid = renderFluid(frame)
        let ctx: CGContext = canvasContext
        ctx.clear(canvasRect)
        ctx.saveGState()
        ctx.addPath(LavaRenderer.pillPath(capsuleRect, radius: radius))
        ctx.clip()

        ctx.draw(baseImage, in: canvasRect)

        // Fluid, clipped to the inside of the border.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: capsuleRect.minY)
        ctx.addPath(LavaRenderer.pillPath(CGRect(x: borderWidth, y: borderWidth, width: capsuleRect.width - 2 * borderWidth,
                                                 height: capsuleRect.height - 2 * borderWidth),
                                          radius: radius - borderWidth))
        ctx.clip()
        ctx.draw(fluid, in: CGRect(origin: .zero, size: capsuleRect.size))
        ctx.restoreGState()

        // ::after inset shadows above the fluid; vial-pulse breathes them.
        ctx.saveGState()
        ctx.setAlpha(CGFloat(frame.pulse))
        ctx.draw(darkInsetImage, in: canvasRect)
        ctx.draw(lightInsetImage, in: canvasRect)
        ctx.restoreGState()

        // Border, kept inside the pill outline.
        let half = borderWidth / 2
        ctx.addPath(LavaRenderer.pillPath(capsuleRect.insetBy(dx: half, dy: half), radius: radius - half))
        ctx.setStrokeColor(LavaRenderer.cgColor(palette.top, alpha: 0.15))
        ctx.setLineWidth(borderWidth)
        ctx.strokePath()
        ctx.restoreGState()
        return ctx.makeImage()!
    }

    /// The fluid alone (gooey neon blobs on transparency), capsule-sized.
    /// Per frame only the mask is redrawn; the colour layer is static.
    func renderFluid(_ frame: LavaFrame) -> CGImage {
        LavaRenderer.drawMask(frame, in: maskContext, scale: scale, capsuleHeight: capsuleRect.height)
        return gooey(mask: maskContext.makeImage()!, hueDegrees: frame.hueDegrees)
    }

    // MARK: - gooey chain (Core Image, public built-in filters only)

    private func gooey(mask: CGImage, hueDegrees: Double) -> CGImage {
        let rect = CGRect(origin: .zero, size: capsulePixels)

        blurFilter.setValue(CIImage(cgImage: mask), forKey: kCIInputImageKey)
        blurFilter.setValue(config.blurSigmaPixels, forKey: kCIInputRadiusKey)

        // feColorMatrix alpha row "0 0 0 22 -9", evaluated on the blurred
        // coverage and written into RGB AND alpha: white with opacity t.
        LavaRenderer.apply(thresholdFilter, to: blurFilter.outputImage,
                           r: (0, 0, 0, 22, -9), g: (0, 0, 0, 22, -9), b: (0, 0, 0, 22, -9), a: (0, 0, 0, 22, -9))
        clampFilter.setValue(thresholdFilter.outputImage, forKey: kCIInputImageKey)
        clampFilter.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputMinComponents")
        clampFilter.setValue(CIVector(x: 1, y: 1, z: 1, w: 1), forKey: "inputMaxComponents")

        // colour × t, alpha t — exact for any colour (see the header).
        multiplyFilter.setValue(clampFilter.outputImage, forKey: kCIInputImageKey)
        multiplyFilter.setValue(CIImage(cgImage: gradientImage), forKey: kCIInputBackgroundImageKey)

        // fluid-colors: hue-rotate(hueDegrees) — the SVG feColorMatrix
        // hueRotate matrix (the CSS one). The context works in sRGB, the
        // space browsers evaluate CSS filters in, so the matrix is exact.
        // CIHueAdjust was tried first: it rotates in a linear working space
        // and overshoots (25° turned azure (0,152,238) into violet
        // (165,40,254) where the browser gives (52,156,255)).
        let radians = hueDegrees * .pi / 180
        let c = cos(radians), s = sin(radians)
        LavaRenderer.apply(hueFilter, to: multiplyFilter.outputImage,
                           r: (0.213 + c * 0.787 - s * 0.213, 0.715 - c * 0.715 - s * 0.715, 0.072 - c * 0.072 + s * 0.928, 0, 0),
                           g: (0.213 - c * 0.213 + s * 0.143, 0.715 + c * 0.285 + s * 0.140, 0.072 - c * 0.072 - s * 0.283, 0, 0),
                           b: (0.213 - c * 0.213 - s * 0.787, 0.715 - c * 0.715 + s * 0.715, 0.072 + c * 0.928 + s * 0.072, 0, 0),
                           a: (0, 0, 0, 1, 0))
        return ciContext.createCGImage(hueFilter.outputImage!, from: rect)!
    }

    private static func apply(_ filter: CIFilter, to input: CIImage?,
                              r: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat),
                              g: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat),
                              b: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat),
                              a: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)) {
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: r.0, y: r.1, z: r.2, w: r.3), forKey: "inputRVector")
        filter.setValue(CIVector(x: g.0, y: g.1, z: g.2, w: g.3), forKey: "inputGVector")
        filter.setValue(CIVector(x: b.0, y: b.1, z: b.2, w: b.3), forKey: "inputBVector")
        filter.setValue(CIVector(x: a.0, y: a.1, z: a.2, w: a.3), forKey: "inputAVector")
        filter.setValue(CIVector(x: r.4, y: g.4, z: b.4, w: a.4), forKey: "inputBiasVector")
    }

    // MARK: - Fluid mask (the bitmap is y-up; capsule points are y-down)

    /// White shapes on transparency: the alpha channel carries the
    /// coverage that gets blurred and thresholded. Colour-independent —
    /// the threshold never sees the palette.
    private static func drawMask(_ frame: LavaFrame, in ctx: CGContext, scale: CGFloat, capsuleHeight: CGFloat) {
        ctx.clear(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        for pool in [frame.bottomPool, frame.topPool] {
            ctx.setFillColor(colour(1, 1, 1, pool.opacity))
            ctx.fillEllipse(in: ellipseRect(pool, scale: scale, capsuleHeight: capsuleHeight))
        }
        ctx.setFillColor(colour(1, 1, 1))
        for droplet in frame.droplets {
            ctx.fillEllipse(in: dropletRect(droplet, scale: scale, capsuleHeight: capsuleHeight))
        }
    }

    private static func flip(_ point: CGPoint, scale: CGFloat, capsuleHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x * scale, y: (capsuleHeight - point.y) * scale)
    }

    private static func ellipseRect(_ pool: LavaPoolState, scale: CGFloat, capsuleHeight: CGFloat) -> CGRect {
        let c = flip(pool.centre, scale: scale, capsuleHeight: capsuleHeight)
        return CGRect(x: c.x - pool.alongRadius * scale, y: c.y - pool.acrossRadius * scale,
                      width: 2 * pool.alongRadius * scale, height: 2 * pool.acrossRadius * scale)
    }

    private static func dropletRect(_ droplet: LavaDropletState, scale: CGFloat, capsuleHeight: CGFloat) -> CGRect {
        let c = flip(droplet.centre, scale: scale, capsuleHeight: capsuleHeight)
        let r = droplet.radius * scale
        return CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
    }

    // MARK: - Colour layer

    /// The colour layer, built once per palette: the ONE gradient along
    /// the capsule (LavaGradient), opaque. 1-bit ordered dithering (Bayer
    /// 4×4) spreads the 8-bit quantisation, so the ramp shows no bands.
    private func makeGradientImage(palette: LavaPalette) -> CGImage {
        let size = capsulePixels
        let width = Int(size.width), height = Int(size.height)
        let ctx = LavaRenderer.makeContext(size: size, opaque: true)!
        let pixels = ctx.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // Bayer 4×4 thresholds centred on 0 (±0.47 of a level); every
        // column averages to 0 over the 4-row period.
        let bayer: [Double] = [0, 8, 2, 10,
                               12, 4, 14, 6,
                               3, 11, 1, 9,
                               15, 7, 13, 5]
        for y in 0..<height {
            for x in 0..<width {
                let tone = LavaGradient.tone(at: (CGFloat(x) + 0.5) / CGFloat(width), palette: palette)
                let dither = (bayer[(y % 4) * 4 + x % 4] - 7.5) / 16.0
                let i = (y * width + x) * 4
                pixels[i] = LavaRenderer.level(tone.r, dither)
                pixels[i + 1] = LavaRenderer.level(tone.g, dither)
                pixels[i + 2] = LavaRenderer.level(tone.b, dither)
                pixels[i + 3] = 255
            }
        }
        return ctx.makeImage()!
    }

    private static func level(_ value: Double, _ dither: Double) -> UInt8 {
        UInt8(max(0, min(255, value + dither)).rounded())
    }

    // MARK: - Static capsule layers

    private static func makeContext(size: CGSize, opaque: Bool = false) -> CGContext? {
        let info = opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast
        return CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                         bytesPerRow: Int(size.width) * 4, space: sRGB, bitmapInfo: info.rawValue)
    }

    private static func colour(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: sRGB, components: [r, g, b, a])!
    }

    /// A palette stop (0…255 per channel) as a CGColor.
    private static func cgColor(_ stop: (r: Double, g: Double, b: Double), alpha: Double) -> CGColor {
        colour(CGFloat(stop.r / 255), CGFloat(stop.g / 255), CGFloat(stop.b / 255), CGFloat(alpha))
    }

    private static func pillPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// Everything OUTSIDE the pill, on a canvas grown by `margin`.
    private func makeFrameImage(capsuleRect: CGRect, margin: CGFloat) -> CGImage {
        let size = CGSize(width: (capsuleRect.width + 2 * margin) * scale, height: (capsuleRect.height + 2 * margin) * scale)
        let ctx = LavaRenderer.makeContext(size: size, opaque: false)!
        ctx.scaleBy(x: scale, y: scale)
        // The canvas stands for the pill rect grown by `margin` on every
        // side: move the origin so (−margin, −margin) is its corner.
        ctx.translateBy(x: margin, y: margin)
        let outer = CGRect(x: -margin, y: -margin, width: capsuleRect.width + 2 * margin, height: capsuleRect.height + 2 * margin)
        ctx.addRect(outer)
        ctx.addPath(LavaRenderer.pillPath(CGRect(origin: .zero, size: capsuleRect.size), radius: radius))
        ctx.setFillColor(LavaRenderer.colour(0, 0, 0, 1))
        ctx.fillPath(using: .evenOdd)
        return ctx.makeImage()!
    }

    /// Draws the frame image through a shadow inside a pill clip: the
    /// frame itself lies outside the clip, only its blurred shadow lands
    /// on the inner edge of the pill = an inset shadow / inner glow.
    private func drawInsetShadow(in ctx: CGContext, offsetPx: CGSize, blurPx: CGFloat, colour: CGColor) {
        ctx.saveGState()
        ctx.addPath(LavaRenderer.pillPath(capsuleRect, radius: radius))
        ctx.clip()
        // Shadow offset/blur are taken in base space (pixels), not in the scaled user space.
        ctx.setShadow(offset: offsetPx, blur: blurPx, color: colour)
        ctx.draw(frameImage, in: CGRect(x: capsuleRect.minX - frameMargin, y: capsuleRect.minY - frameMargin,
                                        width: capsuleRect.width + 2 * frameMargin, height: capsuleRect.height + 2 * frameMargin))
        ctx.restoreGState()
    }

    /// One ::after inset shadow on its own layer, so the vial pulse can
    /// breathe both by alpha.
    private func makeInsetImage(offsetPx: CGSize, blurPx: CGFloat, colour: CGColor) -> CGImage {
        let ctx = LavaRenderer.makeContext(size: CGSize(width: canvasRect.width * scale, height: canvasRect.height * scale))!
        ctx.scaleBy(x: scale, y: scale)
        drawInsetShadow(in: ctx, offsetPx: offsetPx, blurPx: blurPx, colour: colour)
        return ctx.makeImage()!
    }

    /// ::before glass highlight: a 170 × 12 source px strip along the
    /// top edge (the source's left), blurred by 1 source px. White on
    /// transparency; the caller draws it at the wanted alpha.
    private func makeHighlightImage() -> CGImage {
        // The strip runs along 85 % of the width: exactly the source's
        // 170 px × 0.6 = 102 pt in the compact capsule, and a long glass
        // highlight in a wide one.
        let thickness = 12 * config.acrossScale
        let gap = 10 * config.acrossScale
        let length = canvasRect.width * 0.85
        let top = capsuleRect.maxY - gap
        let strip = CGRect(x: canvasRect.midX - length / 2, y: top - thickness, width: length, height: thickness)
        let pixels = CGSize(width: canvasRect.width * scale, height: canvasRect.height * scale)
        let ctx = LavaRenderer.makeContext(size: pixels)!
        ctx.scaleBy(x: scale, y: scale)
        ctx.addPath(LavaRenderer.pillPath(strip, radius: thickness / 2))
        ctx.setFillColor(LavaRenderer.colour(1, 1, 1))
        ctx.fillPath()
        let blur = CIFilter(name: "CIGaussianBlur")!
        blur.setValue(CIImage(cgImage: ctx.makeImage()!), forKey: kCIInputImageKey)
        blur.setValue(1 * config.acrossScale * scale, forKey: kCIInputRadiusKey)
        return ciContext.createCGImage(blur.outputImage!, from: CGRect(origin: .zero, size: pixels))!
    }

    /// Body gradient + inner glows + highlight strip. The glows and the
    /// border take the palette colours, so the glass matches the fluid.
    private func makeBaseImage(palette: LavaPalette) -> CGImage {
        let ctx = LavaRenderer.makeContext(size: CGSize(width: canvasRect.width * scale, height: canvasRect.height * scale))!
        ctx.scaleBy(x: scale, y: scale)
        ctx.saveGState()
        ctx.addPath(LavaRenderer.pillPath(capsuleRect, radius: radius))
        ctx.clip()

        // linear-gradient(180deg, #050b14, #020408) — top → bottom.
        let body = CGGradient(colorsSpace: LavaRenderer.sRGB,
                              colors: [LavaRenderer.colour(5 / 255, 11 / 255, 20 / 255), LavaRenderer.colour(2 / 255, 4 / 255, 8 / 255)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(body, start: CGPoint(x: 0, y: capsuleRect.maxY), end: CGPoint(x: 0, y: capsuleRect.minY), options: [])

        // Inset glows of the vial: a faint neon haze inside the glass —
        // the pool colour near the left end, the far colour near the right.
        drawInsetShadow(in: ctx, offsetPx: CGSize(width: -4 * scale, height: 0), blurPx: 10 * scale, colour: LavaRenderer.cgColor(palette.bottom, alpha: 0.10))
        drawInsetShadow(in: ctx, offsetPx: CGSize(width: 4 * scale, height: 0), blurPx: 10 * scale, colour: LavaRenderer.cgColor(palette.top, alpha: 0.12))
        drawInsetShadow(in: ctx, offsetPx: .zero, blurPx: 6 * scale, colour: LavaRenderer.cgColor(palette.top, alpha: 0.10))

        let highlight = makeHighlightImage()
        ctx.setAlpha(0.10)
        ctx.draw(highlight, in: canvasRect)
        ctx.setAlpha(1)
        ctx.restoreGState()
        return ctx.makeImage()!
    }
}
