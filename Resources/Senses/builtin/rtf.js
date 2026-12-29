// Blueprint: | `rtf.js` | Rich text reader |
function read(request) { SenseRTF.readFormat("rtf", request); }
function watch() { sense.source.watch(); }
function changed(material) { NativeKit.changed(material); }
