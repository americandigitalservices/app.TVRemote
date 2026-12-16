import Foundation
import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage

extension Image {
    init(platformImage: PlatformImage) {
        self.init(nsImage: platformImage)
    }
}

enum PlatformStorage {
    static var defaultConfigDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/apple-tv-remote", isDirectory: true)
    }
}

enum PlatformDevice {
    static var localizedName: String {
        Host.current().localizedName ?? "Mac"
    }
    static let companionModel = "MacBookPro18,1"
}

enum PlatformHaptics {
    @MainActor static func tap() {}
    @MainActor static func selection() {}
    @MainActor static func medium() {}
    @MainActor static func hold() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}

extension View {
    func platformHelp(_ text: String) -> some View {
        self.help(text)
    }

    @ViewBuilder
    func platformLinkButton(color: Color? = nil) -> some View {
        if let color {
            self.buttonStyle(.link).foregroundColor(color)
        } else {
            self.buttonStyle(.link)
        }
    }
}
#else
import UIKit
typealias PlatformImage = UIImage

extension Image {
    init(platformImage: PlatformImage) {
        self.init(uiImage: platformImage)
    }
}

enum PlatformStorage {
    static var defaultConfigDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DansTVRemote", isDirectory: true)
    }
}

enum PlatformDevice {
    static var localizedName: String {
        let raw = ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: "")
        return raw.isEmpty ? "iPhone" : raw
    }
    static let companionModel = "iPhone16,1"
}

enum PlatformHaptics {
    @MainActor static func tap() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }

    @MainActor static func selection() {
        let gen = UISelectionFeedbackGenerator()
        gen.selectionChanged()
    }

    @MainActor static func medium() {
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred()
    }

    @MainActor static func hold() {
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred()
    }
}

extension View {
    func platformHelp(_ text: String) -> some View {
        self.accessibilityLabel(text)
    }

    func platformLinkButton(color: Color? = nil) -> some View {
        self.buttonStyle(.plain).foregroundColor(color ?? .accentColor)
    }
}
#endif
