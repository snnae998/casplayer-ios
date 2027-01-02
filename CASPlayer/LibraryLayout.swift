import SwiftUI
import UIKit

/// 以导航栏、侧边栏和分屏占用空间之后的可用宽度排版。
struct LibraryLayout {
    let width: CGFloat
    let isPad: Bool

    init(width: CGFloat) {
        self.width = min(max(0, width), 1520)
        self.isPad = UIDevice.current.userInterfaceIdiom == .pad
    }

    var wide: Bool { isPad && width >= 600 }
    var inset: CGFloat { wide ? (width >= 1000 ? 32 : 24) : 16 }
    var spacing: CGFloat { wide ? 16 : 12 }
    var innerWidth: CGFloat { max(0, width - 2 * inset) }

    // 横滚和网格按同一列宽排，窗口变宽时优先增加可见海报数。
    private var posterCount: Int {
        max(1, Int((innerWidth + spacing) / ((wide ? 122 : 104) + spacing)))
    }
    var posterColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top),
              count: posterCount)
    }
    var posterWidth: CGFloat {
        wide ? cellWidth(count: posterCount) : 108
    }
    var continueWidth: CGFloat {
        let count = max(2, Int(((innerWidth + spacing) / 260).rounded()))
        return wide ? cellWidth(count: count) : 240
    }
    var episodesPerPage: Int {
        wide ? max(3, Int(((innerWidth + spacing) / 228).rounded())) : 2
    }
    var seasonColumns: Int {
        wide ? max(1, Int((innerWidth + spacing) / (338 + spacing))) : 1
    }
    var settingsColumns: Int { isPad && width >= 740 ? 2 : 1 }

    func cellWidth(count: Int) -> CGFloat {
        (innerWidth + spacing) / CGFloat(count) - spacing
    }

    var heroHeight: CGFloat {
        if wide { return min(350, max(244, innerWidth * 0.32)) }
        return isPad ? min(400, innerWidth * 1.15) : 400
    }
    var compactHeroAspect: CGFloat {
        isPad ? max(1, innerWidth) / max(1, heroHeight) : 4.0 / 4.6
    }
}

/// 每个导航页单独量宽，弹窗中的搜索页也能使用自己的尺寸。
struct LibraryScrollView<Content: View>: View {
    @ViewBuilder let content: (LibraryLayout) -> Content

    var body: some View {
        GeometryReader { proxy in
            let layout = LibraryLayout(width: proxy.size.width)
            ScrollView {
                if !layout.isPad {
                    Color.clear.frame(height: 0).scrollOffsetMarker
                }
                VStack(spacing: 8) {
                    content(layout)
                }
                .frame(width: layout.width)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct PosterGrid: View {
    let items: [SeriesItem]
    let layout: LibraryLayout

    var body: some View {
        LazyVGrid(columns: layout.posterColumns, spacing: layout.wide ? 22 : 16) {
            ForEach(items) { item in
                NavigationLink(destination: SeriesDetailView(item: item)) {
                    PosterCard(item: item)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// iPad 横幅保留完整海报，向左延展同一张图的颜色作为标题区的背景。
struct FeaturedBanner: View {
    let item: SeriesItem
    let subtitle: String
    let layout: LibraryLayout

    var body: some View {
        let height = layout.heroHeight
        let inset = height * 0.12
        ZStack {
            Color(white: 0.12)
            CachedAsyncImage(url: item.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.clear
            }
            .frame(width: layout.innerWidth, height: height)
            .blur(radius: 24)
            .overlay(LinearGradient(colors: [.black.opacity(0.76), .black.opacity(0.24)],
                                    startPoint: .leading, endPoint: .trailing))

            HStack(spacing: inset) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.title)
                        .font(.system(size: min(38, height * 0.115), weight: .bold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text("查看详情")
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).frame(height: 40)
                    .foregroundStyle(.black)
                    .background(.white, in: Capsule())
                    .padding(.top, 6)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 0)
                AdaptiveRemoteImage(url: item.posterURL, aspect: 2.0 / 3.0)
                    .frame(width: (height - 44) * 2 / 3, height: height - 44)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            }
            .padding(.leading, inset)
            .padding(.trailing, layout.innerWidth * 0.10)
        }
        .frame(width: layout.innerWidth, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
