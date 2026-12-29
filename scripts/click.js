// A real mouse click in a NetWatch window, for the CI scripts.
//   osascript -l JavaScript scripts/click.js <window level> <x> <y>
// Level 0 is the main window, 3 the floating question. Negative positions count from the right and bottom edge.
ObjC.import("CoreGraphics");

function run([level, x, y]) {
  const onScreen = 1, all = 0;
  const windows = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(onScreen, all)));
  const window = windows.find(w => ["NetWatch", "NetWatch Dashboard"].includes(w.kCGWindowOwnerName) && w.kCGWindowLayer === Number(level) && w.kCGWindowBounds.Height > 60);
  if (!window) return "no window";
  const { X, Y, Width, Height } = window.kCGWindowBounds;
  const point = { x: X + (x < 0 ? Width : 0) + Number(x), y: Y + (y < 0 ? Height : 0) + Number(y) };
  for (const type of [$.kCGEventMouseMoved, $.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp]) {
    $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent($(), type, point, $.kCGMouseButtonLeft));
    delay(0.2);
  }
  return `clicked ${point.x}, ${point.y}`;
}
