#!/usr/bin/env swift
//
//  render_svg_icon.swift
//  Zero-dependency macOS native SVG -> AppIcon.iconset PNG generator using WebKit + CoreGraphics.
//
//  Usage: swift Scripts/render_svg_icon.swift <input.svg> <output.iconset-dir>
//

import AppKit
import Foundation
import WebKit

@MainActor
final class SVGIconRenderer: NSObject, WKNavigationDelegate {
    private let svgURL: URL
    private let iconsetDir: URL
    private let webView: WKWebView
    private let window: NSWindow

    init(svgURL: URL, iconsetDir: URL) {
        self.svgURL = svgURL
        self.iconsetDir = iconsetDir

        let config = WKWebViewConfiguration()
        let frame = NSRect(x: 0, y: 0, width: 1024, height: 1024)
        self.webView = WKWebView(frame: frame, configuration: config)
        self.webView.setValue(false, forKey: "drawsBackground")

        self.window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.window.isOpaque = false
        self.window.backgroundColor = .clear
        self.window.contentView = self.webView

        super.init()
        self.webView.navigationDelegate = self
    }

    func start() {
        guard let svgContent = try? String(contentsOf: svgURL, encoding: .utf8) else {
            fputs("Error: failed to read SVG at \(svgURL.path)\n", stderr)
            exit(1)
        }
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body {
            margin: 0;
            padding: 0;
            width: 1024px;
            height: 1024px;
            overflow: hidden;
            background: transparent;
          }
          svg {
            display: block;
            width: 1024px;
            height: 1024px;
          }
        </style>
        </head>
        <body>\(svgContent)</body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: svgURL.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Give WebKit one compositor turn to finalize filters/gradients before snapshotting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let snapConfig = WKSnapshotConfiguration()
            snapConfig.rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
            snapConfig.snapshotWidth = NSNumber(value: 1024)
            webView.takeSnapshot(with: snapConfig) { image, error in
                if let error {
                    fputs("Error: snapshot failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
                guard let image, let cgImage = Self.extractCGImage(from: image) else {
                    fputs("Error: failed to obtain CGImage from snapshot\n", stderr)
                    exit(1)
                }
                do {
                    try Self.writeIconset(from: cgImage, to: self.iconsetDir)
                    exit(0)
                } catch {
                    fputs("Error: failed to write iconset: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fputs("Error: navigation failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

    private static func extractCGImage(from image: NSImage) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: 1024, height: 1024)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private static func writeIconset(from master: CGImage, to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let entries: [(name: String, pixels: Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024),
        ]

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for entry in entries {
            guard let ctx = CGContext(
                data: nil,
                width: entry.pixels,
                height: entry.pixels,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw NSError(domain: "SVGIconRenderer", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to create CGContext for \(entry.name)",
                ])
            }
            ctx.interpolationQuality = .high
            ctx.clear(CGRect(x: 0, y: 0, width: entry.pixels, height: entry.pixels))
            ctx.draw(master, in: CGRect(x: 0, y: 0, width: entry.pixels, height: entry.pixels))

            guard let scaled = ctx.makeImage() else {
                throw NSError(domain: "SVGIconRenderer", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to make CGImage for \(entry.name)",
                ])
            }
            let rep = NSBitmapImageRep(cgImage: scaled)
            rep.size = NSSize(width: entry.pixels, height: entry.pixels)
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "SVGIconRenderer", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to encode PNG for \(entry.name)",
                ])
            }
            try pngData.write(to: dir.appendingPathComponent(entry.name), options: .atomic)
        }
    }
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: render_svg_icon.swift <input.svg> <output.iconset-dir>\n", stderr)
    exit(2)
}

let svgURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)

var keepAliveRenderer: SVGIconRenderer?
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)

    let renderer = SVGIconRenderer(svgURL: svgURL, iconsetDir: outDir)
    keepAliveRenderer = renderer
    renderer.start()

    // Safety timeout in case WebKit stalls.
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
        fputs("Error: SVG rendering timed out\n", stderr)
        exit(1)
    }

    app.run()
}
