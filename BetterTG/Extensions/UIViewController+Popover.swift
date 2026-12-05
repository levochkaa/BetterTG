// UIViewController+Popover.swift

import UIKit

extension UIViewController {
    /// Gives an action sheet or a share sheet its popover's source, which iPad requires: `source`, or the middle of
    /// this screen with no arrow. A phone ignores it.
    func anchorPopover(of controller: UIViewController, to source: UIView? = nil) {
        guard let popover = controller.popoverPresentationController,
              popover.sourceView == nil, popover.sourceItem == nil
        else { return }
        if let source {
            popover.sourceView = source
            popover.sourceRect = source.bounds
        } else {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
    }
}
