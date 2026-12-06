import CoreGraphics
import Foundation

/// Centered ID-1 rectangle the camera sheet draws so a physical card can be lined up.
/// `lengthFraction` caps both width and height as a share of the preview.
public func cardGuideRect(in viewSize: CGSize, lengthFraction: CGFloat = 0.72) -> CGRect {
    guard viewSize.width > 1, viewSize.height > 1, lengthFraction > 0 else { return .zero }
    let aspect = CGFloat(printCardWidthMillimetres / printCardHeightMillimetres)
    let maxWidth = viewSize.width * lengthFraction
    let maxHeight = viewSize.height * lengthFraction
    var width = maxWidth
    var height = width / aspect
    if height > maxHeight {
        height = maxHeight
        width = height * aspect
    }
    return CGRect(
        x: (viewSize.width - width) / 2,
        y: (viewSize.height - height) / 2,
        width: width,
        height: height
    )
}

/// Visible video rectangle when a preview uses aspect-fit inside `viewSize`.
/// Origin is the top-left of the view, matching SwiftUI.
public func fittedVideoRect(videoPixelSize: CGSize, viewSize: CGSize) -> CGRect {
    guard videoPixelSize.width > 0, videoPixelSize.height > 0,
          viewSize.width > 0, viewSize.height > 0 else { return .zero }
    let videoAspect = videoPixelSize.width / videoPixelSize.height
    let viewAspect = viewSize.width / viewSize.height
    let displayed: CGSize
    if videoAspect > viewAspect {
        displayed = CGSize(width: viewSize.width, height: viewSize.width / videoAspect)
    } else {
        displayed = CGSize(width: viewSize.height * videoAspect, height: viewSize.height)
    }
    return CGRect(
        x: (viewSize.width - displayed.width) / 2,
        y: (viewSize.height - displayed.height) / 2,
        width: displayed.width,
        height: displayed.height
    )
}

/// Centered region of the camera frame that remains visible when the preview is scaled by `zoom`
/// around the middle of the view. A centered rect, so it is valid for both image origins.
public func zoomedVideoRect(videoPixelSize: CGSize, viewSize: CGSize, zoom: CGFloat) -> CGRect {
    let factor = max(zoom, 1)
    let bounds = CGRect(origin: .zero, size: videoPixelSize)
    guard videoPixelSize.width > 1, videoPixelSize.height > 1 else { return .null }
    guard viewSize.width > 1, viewSize.height > 1 else {
        return centeredZoomRect(videoPixelSize: videoPixelSize, zoom: factor)
    }

    let fitted = fittedVideoRect(videoPixelSize: videoPixelSize, viewSize: viewSize)
    let visibleView = CGRect(
        x: (viewSize.width - viewSize.width / factor) / 2,
        y: (viewSize.height - viewSize.height / factor) / 2,
        width: viewSize.width / factor,
        height: viewSize.height / factor
    )
    let intersection = visibleView.intersection(fitted)
    guard fitted.width > 1, fitted.height > 1, !intersection.isNull, intersection.width > 1, intersection.height > 1 else {
        return centeredZoomRect(videoPixelSize: videoPixelSize, zoom: factor)
    }

    let scaleX = videoPixelSize.width / fitted.width
    let scaleY = videoPixelSize.height / fitted.height
    let raw = CGRect(
        x: (intersection.minX - fitted.minX) * scaleX,
        y: (intersection.minY - fitted.minY) * scaleY,
        width: intersection.width * scaleX,
        height: intersection.height * scaleY
    ).integral
    let clamped = raw.intersection(bounds)
    guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else { return .null }
    return clamped
}

private func centeredZoomRect(videoPixelSize: CGSize, zoom: CGFloat) -> CGRect {
    let width = videoPixelSize.width / zoom
    let height = videoPixelSize.height / zoom
    return CGRect(
        x: (videoPixelSize.width - width) / 2,
        y: (videoPixelSize.height - height) / 2,
        width: width,
        height: height
    ).integral
}

/// Crop rectangle in image pixels, origin at the top left, for `CGImage.cropping(to:)`.
/// Returns a null rect when the guide misses the video.
public func cgImageCropRect(videoPixelSize: CGSize, viewSize: CGSize, guideRect: CGRect) -> CGRect {
    let content = fittedVideoRect(videoPixelSize: videoPixelSize, viewSize: viewSize)
    guard content.width > 0, content.height > 0 else { return .null }
    let intersection = guideRect.intersection(content)
    guard !intersection.isNull, intersection.width > 1, intersection.height > 1 else { return .null }

    let scaleX = videoPixelSize.width / content.width
    let scaleY = videoPixelSize.height / content.height
    let x = (intersection.minX - content.minX) * scaleX
    let y = (intersection.minY - content.minY) * scaleY
    let width = intersection.width * scaleX
    let height = intersection.height * scaleY
    let raw = CGRect(x: x, y: y, width: width, height: height).integral
    let bounds = CGRect(origin: .zero, size: videoPixelSize)
    let clamped = raw.intersection(bounds)
    guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else { return .null }
    return clamped
}

/// Maps `guideRect` (in top-left view coordinates) directly into full-sensor video pixel coordinates
/// when the preview layer scales around the view center by `zoom`. Unlike `zoomedVideoRect` +
/// `cgImageCropRect`, this keeps the full sensor frame intact so card edges near or slightly outside
/// the guide are never pre-clipped.
public func fullFrameGuideRect(
    videoPixelSize: CGSize,
    viewSize: CGSize,
    guideRect: CGRect,
    zoom: CGFloat
) -> CGRect {
    let factor = max(zoom, 1)
    let fitted = fittedVideoRect(videoPixelSize: videoPixelSize, viewSize: viewSize)
    guard fitted.width > 1, fitted.height > 1,
          guideRect.width > 1, guideRect.height > 1 else { return .null }

    let centerX = viewSize.width / 2
    let centerY = viewSize.height / 2
    let unzoomedGuide = CGRect(
        x: centerX + (guideRect.minX - centerX) / factor,
        y: centerY + (guideRect.minY - centerY) / factor,
        width: guideRect.width / factor,
        height: guideRect.height / factor
    )
    let intersection = unzoomedGuide.intersection(fitted)
    guard !intersection.isNull, intersection.width > 1, intersection.height > 1 else { return .null }

    let scaleX = videoPixelSize.width / fitted.width
    let scaleY = videoPixelSize.height / fitted.height
    let raw = CGRect(
        x: (intersection.minX - fitted.minX) * scaleX,
        y: (intersection.minY - fitted.minY) * scaleY,
        width: intersection.width * scaleX,
        height: intersection.height * scaleY
    ).integral
    let bounds = CGRect(origin: .zero, size: videoPixelSize)
    let clamped = raw.intersection(bounds)
    guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else { return .null }
    return clamped
}

/// Maps a point in full-sensor video pixels (top-left origin) into preview view coordinates
/// (top-left origin), accounting for aspect-fit letterboxing, centered `zoom`, and optional
/// horizontal mirroring of the preview layer.
public func viewPoint(
    fromVideoPixel point: CGPoint,
    videoPixelSize: CGSize,
    viewSize: CGSize,
    zoom: CGFloat,
    mirrored: Bool = false
) -> CGPoint {
    let factor = max(zoom, 1)
    let fitted = fittedVideoRect(videoPixelSize: videoPixelSize, viewSize: viewSize)
    guard fitted.width > 0, fitted.height > 0,
          videoPixelSize.width > 0, videoPixelSize.height > 0 else { return .zero }

    let layerX = fitted.minX + point.x * fitted.width / videoPixelSize.width
    let layerY = fitted.minY + point.y * fitted.height / videoPixelSize.height
    let centerX = viewSize.width / 2
    let centerY = viewSize.height / 2
    let rawX = centerX + (layerX - centerX) * factor
    let viewY = centerY + (layerY - centerY) * factor
    let viewX = mirrored ? (viewSize.width - rawX) : rawX
    return CGPoint(x: viewX, y: viewY)
}
