@testable import AgentHubAppUI
import AgentHubCore
import AppKit
import SwiftUI
import XCTest

final class AgentIconRenderingTests: XCTestCase {
    @MainActor
    func testEveryAgentResolvesBundledArtwork() {
        for product in LocalAgentProduct.allCases {
            let name = HubAgentIcon.artworkName(for: product)
            let image = HubAgentIcon.bundledImage(for: product)
            XCTAssertNotNil(image, "\(product.rawValue) is missing \(name)")
            XCTAssertGreaterThan(image?.size.width ?? 0, 0, product.rawValue)
            XCTAssertGreaterThan(image?.size.height ?? 0, 0, product.rawValue)
        }
    }

    @MainActor
    func testEveryAgentDrawsVisibleArtworkInBothThemes() throws {
        for palette in [HubPalette.light, .dark] {
            for product in LocalAgentProduct.allCases {
                let renderer = ImageRenderer(content:
                    HubAgentIcon(product: product, size: 32)
                        .environment(\.hubPalette, palette)
                )
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage, product.rawValue)
                let bitmap = NSBitmapImageRep(cgImage: image)
                var visiblePixels = 0
                var totalBrightness = 0.0
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              color.alphaComponent > 0.5 else { continue }
                        visiblePixels += 1
                        totalBrightness += (color.redComponent + color.greenComponent + color.blueComponent) / 3
                    }
                }
                let context = "\(product.rawValue), dark=\(palette.isDark)"
                XCTAssertGreaterThan(visiblePixels, 100, "Empty or missing artwork: \(context)")
                if visiblePixels > 0, product == .codex || product == .grok {
                    let brightness = totalBrightness / Double(visiblePixels)
                    if palette.isDark {
                        XCTAssertGreaterThan(brightness, 0.7, context)
                    } else {
                        XCTAssertLessThan(brightness, 0.3, context)
                    }
                }
            }
        }
    }
}
