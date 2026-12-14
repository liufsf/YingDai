import SwiftUI

import UIKit

// iOS 17+ · Deep ocean at night, warm paper by day.
enum YDTheme {
    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light })
    }

    static let background = adaptive(
        UIColor(red: 0.975, green: 0.965, blue: 0.945, alpha: 1),
        UIColor(red: 0.035, green: 0.065, blue: 0.115, alpha: 1))
    static let surface = adaptive(
        UIColor(red: 1, green: 0.995, blue: 0.980, alpha: 1),
        UIColor(red: 0.065, green: 0.105, blue: 0.170, alpha: 1))
    static let elevated = adaptive(
        UIColor(red: 0.940, green: 0.925, blue: 0.895, alpha: 1),
        UIColor(red: 0.090, green: 0.140, blue: 0.215, alpha: 1))
    // Dark amber maintains text/icon contrast against warm light surfaces.
    static let gold = adaptive(
        UIColor(red: 0.49, green: 0.30, blue: 0.055, alpha: 1),
        UIColor(red: 0.98, green: 0.77, blue: 0.36, alpha: 1))
    static let text = adaptive(
        UIColor(red: 0.10, green: 0.16, blue: 0.22, alpha: 1),
        UIColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1))
    static let muted = adaptive(
        UIColor(red: 0.37, green: 0.40, blue: 0.43, alpha: 1),
        UIColor(red: 0.60, green: 0.67, blue: 0.76, alpha: 1))
    static let line = adaptive(
        UIColor(red: 0.15, green: 0.20, blue: 0.25, alpha: 0.12),
        UIColor(white: 1, alpha: 0.08))
    static let success = adaptive(
        UIColor(red: 0.13, green: 0.40, blue: 0.31, alpha: 1),
        UIColor(red: 0.45, green: 0.79, blue: 0.67, alpha: 1))

    static let posterPalettes: [[Color]] = [
        [Color(red: 0.22, green: 0.40, blue: 0.49), Color(red: 0.07, green: 0.13, blue: 0.24)],
        [Color(red: 0.59, green: 0.37, blue: 0.25), Color(red: 0.17, green: 0.12, blue: 0.19)],
        [Color(red: 0.32, green: 0.35, blue: 0.54), Color(red: 0.10, green: 0.12, blue: 0.25)],
        [Color(red: 0.25, green: 0.44, blue: 0.37), Color(red: 0.07, green: 0.16, blue: 0.19)]
    ]
}

// Never load arbitrary source links as artwork or send credentials with image requests.
enum YDArtworkURL {
    static func trusted(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "image.tmdb.org",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url
    }
}

struct YDBackground: View {
    var body: some View {
        LinearGradient(
            colors: [YDTheme.surface.opacity(0.75), YDTheme.background, YDTheme.background],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}

struct YDCard<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YDTheme.surface, in: RoundedRectangle(cornerRadius: 20))
            .overlay {
                RoundedRectangle(cornerRadius: 20).stroke(YDTheme.line, lineWidth: 1)
            }
    }
}

struct YDBadge: View {
    let text: String
    var symbol: String? = nil
    var color: Color = YDTheme.gold

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct YDModeNotice: View {
    let isDemo: Bool

    var body: some View {
        // Only the demo banner is meaningful; real mode needs no standing disclaimer.
        if isDemo {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "sparkles")
                    .foregroundStyle(YDTheme.gold)
                Text("演示模式 · 示例资源与进度，不会触发实际下载。")
                    .font(.caption)
                    .foregroundStyle(YDTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(YDTheme.gold.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
        }
    }
}

struct YDEmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(YDTheme.gold)
                .padding(.bottom, 4)
            Text(title).font(.headline).foregroundStyle(YDTheme.text)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(YDTheme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 42)
        .accessibilityElement(children: .combine)
    }
}

struct YDPoster: View {
    let title: String
    let accent: Int
    var isDemo = false
    var large = false
    var posterURL: String? = nil

    var body: some View {
        Group {
            if let url = YDArtworkURL.trusted(posterURL) {
                GeometryReader { proxy in
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .clipped()
                                .accessibilityLabel("\(title)，TMDB 海报")
                        } else {
                            placeholder
                        }
                    }
                }
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: large ? 22 : 15))
            } else {
                placeholder
            }
        }
    }

    private var palette: [Color] {
        let count = YDTheme.posterPalettes.count
        // Remainder normalization also handles negative accents without abs(Int.min).
        return YDTheme.posterPalettes[((accent % count) + count) % count]
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { proxy in
                Circle()
                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
                    .frame(width: proxy.size.width * 1.35)
                    .offset(x: proxy.size.width * 0.15, y: proxy.size.height * 0.2)
                Circle()
                    .fill(Color.white.opacity(0.045))
                    .frame(width: proxy.size.width * 0.85)
                    .offset(x: -proxy.size.width * 0.3, y: -proxy.size.width * 0.1)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("影 袋").font(.system(size: 9, weight: .medium, design: .serif))
                    Spacer(minLength: 0)
                    if isDemo { YDBadge(text: "示例") }
                }
                .foregroundStyle(Color.white.opacity(0.7))
                Spacer(minLength: 12)
                Image(systemName: "film")
                    .font(.system(size: large ? 40 : 27, weight: .ultraLight))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .padding(.bottom, 16)
                Text(title)
                    .font(large ? .title2.weight(.semibold) : .headline)
                    .foregroundStyle(.white)
                    .lineLimit(3)
                Text("本地设计封面")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .padding(.top, 7)
            }
            .padding(large ? 24 : 14)
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: large ? 22 : 15))
        .overlay {
            RoundedRectangle(cornerRadius: large ? 22 : 15)
                .stroke(Color.white.opacity(0.09), lineWidth: 1)
        }
        .accessibilityLabel("\(title)，本地渐变封面\(isDemo ? "，演示示例" : "")")
    }
}

struct YDPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(YDTheme.background)
            .background(YDTheme.gold, in: RoundedRectangle(cornerRadius: 14))
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
    }
}

struct YDErrorAlert: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert("未能完成", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("知道了", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "请稍后重试。")
        }
    }
}

extension View {
    func ydErrorAlert(_ message: Binding<String?>) -> some View {
        modifier(YDErrorAlert(message: message))
    }
}
