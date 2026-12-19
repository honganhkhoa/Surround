// Presses a pose button (Closed, Open, ...) in the Device Hub window that
// shows the named simulator. Usage:
//   osascript -l JavaScript device-hub-pose.js "<simulator name>" <pose>
// Device Hub must already show the simulator in a window whose title begins
// with its name. Needs Accessibility access for the calling terminal.
ObjC.import('ApplicationServices'); ObjC.import('AppKit');
function raw(el, key) { var o = Ref(); return $.AXUIElementCopyAttributeValue(el, $(key), o) === 0 ? o[0] : null; }
function attr(el, key) { var v = raw(el, key); if (!v) return ''; try { return String(ObjC.unwrap(ObjC.castRefToObject(v))); } catch (e) { return ''; } }
function list(el, key) { var v = raw(el, key); if (!v) return []; var a = ObjC.castRefToObject(v), r = []; for (var i = 0; i < a.count; i++) r.push(a.objectAtIndex(i)); return r; }
function walk(el, depth, fn) { if (fn(el) === true) return true; if (depth <= 0) return false; var k = list(el, 'AXChildren'); for (var i = 0; i < k.length; i++) if (walk(k[i], depth - 1, fn)) return true; return false; }
function run(argv) {
  if (argv.length !== 2) throw Error('Usage: device-hub-pose.js <simulator name> <pose>');
  var name = argv[0], pose = argv[1];
  var apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('com.apple.dt.Devices');
  if (Number(apps.count) !== 1) throw Error("Expected one running Device Hub, found " + Number(apps.count));
  var app = $.AXUIElementCreateApplication(apps.objectAtIndex(0).processIdentifier);
  var windows = list(app, 'AXWindows').filter(function (w) { return attr(w, 'AXTitle').indexOf(name) === 0; });
  if (windows.length !== 1) throw Error('Expected one Device Hub window for ' + name + ', found ' + windows.length);
  var buttons = [];
  walk(windows[0], 14, function (e) {
    if (attr(e, 'AXRole') === 'AXButton' && (attr(e, 'AXDescription') === pose || attr(e, 'AXTitle') === pose)) buttons.push(e);
  });
  if (buttons.length !== 1) throw Error('Expected one ' + pose + ' button, found ' + buttons.length);
  var result = $.AXUIElementPerformAction(buttons[0], $('AXPress'));
  if (Number(result) !== 0) throw Error('Pressing ' + pose + ' returned ' + result);
  return 'pressed ' + pose + ' in ' + attr(windows[0], 'AXTitle');
}
