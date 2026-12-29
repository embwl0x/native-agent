// Blueprint: | `key.js` | Keynote slide reader |
// Slide-order text labels use placeholder roles, never archive identifiers.
function read(request) { SenseIWork.readFormat("key", request); }
function watch() { sense.source.watch(); }
function changed(material) { NativeKit.changed(material); }
