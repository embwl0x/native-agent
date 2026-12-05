/* NativeAgent ability
{"id":"make-title","kind":"ability","version":1,
 "reach":{"capabilities":[]},"face":{"projection":true},
 "record":{"description":"The title of a Make preview, from its decoded HTML title, prompt or filename.","actions":[],"inputSchema":{"type":"object","required":["html","filename"]}}}
*/
function face(input) {
    // Foundation's whitespacesAndNewlines, including NEL and excluding BOM.
    const trim = text => text.replace(/^[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+|[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+$/g, "");
    let title = input.title;
    if (!title && input.prompt !== null) title = trim(input.prompt);
    if (!title) title = input.filename;
    return {sections:[{id:"preview",rows:[{id:"title",title}]}]};
}
