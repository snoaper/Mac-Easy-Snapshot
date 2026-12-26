import Foundation

func runWindowReservationChecks() {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let visible = CGRect(x: 0, y: 70, width: 1728, height: 1009)
    let shelf = CGRect(x: 1658, y: 70, width: 70, height: 1009)
    let area = ShelfWorkArea(display: screen, visible: visible, shelf: shelf, mode: .beside)

    // NSWindow uses bottom-left coordinates, AX windows use top-left.
    precondition(area.shelf == CGRect(x: 1658, y: 38, width: 70, height: 1009))
    let maximized = CGRect(x: 0, y: 38, width: 1728, height: 1009)
    let cover = ShelfWorkArea(display: screen, visible: visible, shelf: shelf)
    precondition(cover.fittedFrame(for: screen) == nil)
    precondition(cover.fittedFrame(for: maximized) == nil)
    precondition(area.fittedFrame(for: maximized) == CGRect(x: 0, y: 38, width: 1658, height: 1009))
    let rightTile = CGRect(x: 864, y: 38, width: 864, height: 1009)
    precondition(area.fittedFrame(for: rightTile) == CGRect(x: 864, y: 38, width: 794, height: 1009))
    let floating = CGRect(x: 1100, y: 238, width: 605, height: 500)
    let fitted = CGRect(x: 1053, y: 238, width: 605, height: 500)
    precondition(area.fittedFrame(for: floating) == fitted)

    for untouched in [fitted, CGRect.zero, floating.offsetBy(dx: 1728, dy: 0),
                      floating.offsetBy(dx: 200, dy: 0), floating.offsetBy(dx: -200, dy: 0),
                      CGRect(x: 1658, y: 0, width: 60, height: 36)] {
        precondition(area.fittedFrame(for: untouched) == nil)
    }

    let dock = ShelfWorkArea(display: screen,
                             visible: CGRect(x: 65, y: 0, width: 1663, height: 1079),
                             shelf: CGRect(x: 1658, y: 0, width: 70, height: 1079), mode: .beside)
    precondition(dock.fittedFrame(for: dock.usable) == CGRect(x: 65, y: 38, width: 1593, height: 1079))
}
