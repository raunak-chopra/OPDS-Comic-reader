import SwiftUI
import UIKit

enum TapZone {
    case left
    case center
    case right
}

/// Hardware-accelerated UIScrollView container for smooth pinch-to-zoom, double-tap zoom,
/// single-page or side-by-side double-page spreads, non-clipping Fit Width zoom,
/// animated Panel-by-Panel Guided View camera panning, and non-conflicting tap zones.
struct ZoomableSpreadView: UIViewRepresentable {
    let spreadKey: String
    let leftImage: UIImage?
    let rightImage: UIImage?
    let pageFit: PageFitMode
    let backgroundColor: UIColor
    var focusRectNormalized: CGRect? = nil
    let onTapZone: (TapZone) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTapZone: onTapZone)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = backgroundColor
        scrollView.contentInsetAdjustmentBehavior = .never
        // Prevent SwiftUI's RTL environment from double-flipping our manually ordered left/right spread images.
        scrollView.semanticContentAttribute = .forceLeftToRight

        let container = UIView()
        container.backgroundColor = .clear
        container.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(container)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .fillEqually
        stack.spacing = 0
        stack.semanticContentAttribute = .forceLeftToRight
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        let leftView = UIImageView()
        leftView.contentMode = .scaleAspectFit
        leftView.clipsToBounds = true

        let rightView = UIImageView()
        rightView.contentMode = .scaleAspectFit
        rightView.clipsToBounds = true

        stack.addArrangedSubview(leftView)
        stack.addArrangedSubview(rightView)

        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            container.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            container.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            container.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            container.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        context.coordinator.containerView = container
        context.coordinator.leftImageView = leftView
        context.coordinator.rightImageView = rightView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        scrollView.backgroundColor = backgroundColor
        context.coordinator.onTapZone = onTapZone

        let leftView = context.coordinator.leftImageView
        let rightView = context.coordinator.rightImageView

        leftView?.image = leftImage
        leftView?.isHidden = (leftImage == nil)

        rightView?.image = rightImage
        rightView?.isHidden = (rightImage == nil)

        let spreadChanged = context.coordinator.lastSpreadKey != spreadKey
        let fitChanged = context.coordinator.lastPageFit != pageFit
        let focusChanged = context.coordinator.lastFocusRect != focusRectNormalized

        // Guided View animated camera zoom to a normalized panel rect
        if let focusRect = focusRectNormalized, rightImage == nil, let img = leftImage {
            if spreadChanged || focusChanged {
                context.coordinator.lastSpreadKey = spreadKey
                context.coordinator.lastPageFit = pageFit
                context.coordinator.lastFocusRect = focusRect
                let animate = !spreadChanged
                DispatchQueue.main.async {
                    Self.applyFocusRect(focusRect, image: img, in: scrollView, animated: animate)
                }
            }
            return
        }

        if spreadChanged || fitChanged || (focusChanged && focusRectNormalized == nil) {
            context.coordinator.lastSpreadKey = spreadKey
            context.coordinator.lastPageFit = pageFit
            context.coordinator.lastFocusRect = focusRectNormalized

            if pageFit == .fitWidth, rightImage == nil, let img = leftImage,
               img.size.width > 0, img.size.height > 0,
               scrollView.bounds.width > 0, scrollView.bounds.height > 0 {
                let viewAspect = scrollView.bounds.width / scrollView.bounds.height
                let imgAspect = img.size.width / img.size.height
                if imgAspect < viewAspect {
                    let targetScale = min(scrollView.maximumZoomScale, viewAspect / imgAspect)
                    scrollView.setZoomScale(targetScale, animated: false)
                    scrollView.contentOffset = .zero
                    return
                }
            }
            if scrollView.zoomScale != 1.0 {
                scrollView.setZoomScale(1.0, animated: focusChanged && !spreadChanged)
            }
        }
    }

    /// Maps a normalized (0...1, top-left origin) panel rectangle onto the rendered AspectFit image rect
    /// inside the scrollView and animates the camera smoothly to frame that panel.
    private static func applyFocusRect(_ normalized: CGRect, image: UIImage, in scrollView: UIScrollView, animated: Bool) {
        let bounds = scrollView.bounds
        guard bounds.width > 0, bounds.height > 0, image.size.width > 0, image.size.height > 0 else { return }

        let viewAspect = bounds.width / bounds.height
        let imgAspect = image.size.width / image.size.height

        let renderedImageRect: CGRect
        if imgAspect > viewAspect {
            let drawW = bounds.width
            let drawH = drawW / imgAspect
            renderedImageRect = CGRect(x: 0, y: (bounds.height - drawH) / 2.0, width: drawW, height: drawH)
        } else {
            let drawH = bounds.height
            let drawW = drawH * imgAspect
            renderedImageRect = CGRect(x: (bounds.width - drawW) / 2.0, y: 0, width: drawW, height: drawH)
        }

        let targetRect = CGRect(
            x: renderedImageRect.minX + normalized.minX * renderedImageRect.width,
            y: renderedImageRect.minY + normalized.minY * renderedImageRect.height,
            width: max(20, normalized.width * renderedImageRect.width),
            height: max(20, normalized.height * renderedImageRect.height)
        )

        if animated {
            UIView.animate(
                withDuration: 0.34,
                delay: 0,
                usingSpringWithDamping: 0.88,
                initialSpringVelocity: 0.3,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                scrollView.zoom(to: targetRect, animated: false)
            }
        } else {
            scrollView.zoom(to: targetRect, animated: false)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onTapZone: (TapZone) -> Void
        var lastSpreadKey: String = ""
        var lastPageFit: PageFitMode = .fitScreen
        var lastFocusRect: CGRect? = nil
        weak var containerView: UIView?
        weak var leftImageView: UIImageView?
        weak var rightImageView: UIImageView?

        init(onTapZone: @escaping (TapZone) -> Void) {
            self.onTapZone = onTapZone
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView = gesture.view as? UIScrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: containerView)
                let scale: CGFloat = 2.25
                let width = scrollView.bounds.width / scale
                let height = scrollView.bounds.height / scale
                let zoomRect = CGRect(
                    x: point.x - width / 2.0,
                    y: point.y - height / 2.0,
                    width: width,
                    height: height
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let location = gesture.location(in: view)
            let ratio = location.x / max(view.bounds.width, 1)
            if ratio < 0.25 {
                onTapZone(.left)
            } else if ratio > 0.75 {
                onTapZone(.right)
            } else {
                onTapZone(.center)
            }
        }
    }
}
