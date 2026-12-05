// IPadWindowControls.swift

import UIKit

extension UIView {
    /// How far iPadOS's window controls reach into a bar's row from the screen's left edge, past its safe area, for a
    /// screen that fills its window's top left corner, as the list's pane or a lone stack does: its bar's buttons start
    /// after them, as the system's bar's do, the way they stop at iPhone Duo's status island. 0 on a full-screen
    /// window, which hides them, in another pane, a sheet or a card, and off iPad.
    var windowControlsLeadingInset: CGFloat {
        guard let window, traitCollection.userInterfaceIdiom == .pad,
              effectiveUserInterfaceLayoutDirection == .leftToRight
        else { return 0 }
        let frame = convert(bounds, to: window)
        // A screen in a column of the split is measured against the column. It may be sliding in from the side.
        let pane = sequence(first: self as UIView, next: \.superview).first { $0 is TelegramSplitPaneView }
        let paneFrame = pane?.convert(pane?.bounds ?? .zero, to: window) ?? window.bounds
        guard paneFrame.minX <= 0.5, abs(frame.width - paneFrame.width) <= 1, abs(frame.minY) <= 1 else { return 0 }
        let cornerAdapted = window.edgeInsets(for: .safeArea(cornerAdaptation: .horizontal)).left
        return max(0, cornerAdapted - window.safeAreaInsets.left)
    }
}
