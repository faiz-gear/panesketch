# ADR 0002: Logical display coordinate boundary

Status: Accepted

Domain rectangles are expressed in logical points in the global top-left screen space used by Accessibility. Layouts use normalized fractions and a stable split tree. `NSScreen.visibleFrame` is in AppKit's bottom-left global space, so Infrastructure converts that display work area once using the primary screen's top edge. AX `kAXPositionAttribute` is already in global screen coordinates with the menu-bar display's top-left origin, so window positions and sizes pass through without a second vertical flip.

`NSScreen.visibleFrame` already excludes the Dock and menu bar for the selected display. No additional reservation is subtracted. Negative display origins and displays above/below the primary display are preserved by the global transform. Independent fixed expectations from SPEC R03 and explicit AppKit-to-AX coordinate tests guard this boundary.

Source: https://developer.apple.com/documentation/applicationservices/kaxpositionattribute
