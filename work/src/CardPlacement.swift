import Foundation

// Anchor the replacement to the original extra-large widget's upper-right edges,
// using screen points. Clamp to the usable area if the Dock or menu bar is moved.
func desktopCardFrame(on screen: CGRect, visible: CGRect, size: CGSize) -> CGRect {
    let right = min(screen.maxX - 16, visible.maxX)
    let top = min(screen.maxY - 46, visible.maxY)
    return CGRect(x: max(visible.minX, right - size.width), y: max(visible.minY, top - size.height),
                  width: size.width, height: size.height)
}
