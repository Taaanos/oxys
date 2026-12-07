import AppKit
import Imaging
import Library
import SwiftUI

/// Compact horizontal burst strip that appears automatically in Loupe when the active photo belongs to a burst.
struct BurstMiniFilmstrip: View {
    let photos: [Photo]
    let currentURL: URL?
    let model: SessionModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnails = BurstMiniThumbnails()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(photos, id: \.url) { photo in
                        let isCurrent = photo.url == currentURL
                        BurstMiniCell(
                            photo: photo,
                            image: thumbnails.image(for: photo, fallback: cachedImage(for: photo)),
                            isCurrent: isCurrent
                        )
                        .id(photo.url)
                        .onTapGesture { model.folder.setCurrent(photo.url) }
                        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
                        .accessibilityLabel(photo.cellLabel(burst: model.folder.burstMember(for: photo.url)))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: photos.count <= 9, vertical: true)
            .frame(maxWidth: 540)
            .glassPlate(in: .rect(cornerRadius: 12))
            .onAppear {
                thumbnails.request(photos)
                if let currentURL { proxy.scrollTo(currentURL, anchor: .center) }
            }
            .onChange(of: photos.map(\.url)) { _, _ in
                thumbnails.request(photos)
            }
            .onChange(of: currentURL) { _, next in
                guard let next else { return }
                if reduceMotion {
                    proxy.scrollTo(next, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(next, anchor: .center) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stack frames")
    }

    private func cachedImage(for photo: Photo) -> CGImage? {
        model.grid.cachedThumbnail(for: photo) ?? model.filmStrip.cachedThumbnail(for: photo)
    }
}

private struct BurstMiniCell: View {
    let photo: Photo
    let image: CGImage?
    let isCurrent: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(white: GridCellView.tileGray))
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .opacity(photo.decision.isReject ? 0.35 : 1)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))

            if photo.decision.isReject {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Plate.reject)
                    .padding(3)
            } else if photo.decision.stars > 0 {
                HStack(spacing: 1) {
                    Image(systemName: "star.fill")
                    if photo.decision.stars > 1 {
                        Text("\(photo.decision.stars)").monospacedDigit()
                    }
                }
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.yellow)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(3)
            }
        }
        .frame(width: 52, height: 38)
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(isCurrent ? Color.white : Color.white.opacity(0.18), lineWidth: isCurrent ? 2 : 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// Lightweight thumbnail loader for the Loupe burst mini-filmstrip, sharing the app's disk thumbnail cache.
@MainActor @Observable
private final class BurstMiniThumbnails {
    private static let edge = 160
    @ObservationIgnored private let loader = GridThumbnailLoader(
        store: FrameLoader.sharedThumbnails,
        concurrency: 2,
        priority: .userInitiated,
        budget: 16 << 20,
        sourceAtLeast: 512
    )
    private var revision = 0

    init() {
        loader.onResolved = { [weak self] _ in self?.revision &+= 1 }
    }

    func request(_ photos: [Photo]) {
        loader.want(photos.map { GridThumbnailLoader.Key(frame: FrameLoader.key(for: $0), edge: Self.edge) })
    }

    func image(for photo: Photo, fallback: CGImage?) -> CGImage? {
        _ = revision
        let key = GridThumbnailLoader.Key(frame: FrameLoader.key(for: photo), edge: Self.edge)
        return loader.image(for: key) ?? fallback
    }
}
