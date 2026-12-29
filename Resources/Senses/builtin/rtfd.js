// Blueprint: | `rtfd.js` | Rich text package reader |
function read(request) { SenseRTF.readFormat("rtfd", request); }
function watch() { sense.source.watch(); }
function changed(material) { NativeKit.changed(material); }
