/* NativeAgent ability
{
  "id":"presentation-copy", "kind":"ability", "version":1,
  "reach":{"capabilities":[],"readPaths":[],"hosts":[],"apps":[]},
  "face":{"projection":true},
  "record":{"description":"Automated conversation titles, over sanitized native presentation facts.","actions":[],"inputSchema":{"type":"object","required":["kind"]}}
}
*/
function face(input) {
    if (input.kind === "conversations") {
        const rows=input.rows.map(r=>({id:r.key,title:face({kind:"conversation",opening:r.opening}).sections[0].rows[0].title}));
        const sections=[];
        for (let i=0;i<rows.length;i+=256) sections.push({id:"conversations:"+i,rows:rows.slice(i,i+256)});
        return {sections};
    }
    let text="";
    if (input.kind === "conversation") {
        const opening=input.opening.trim();
        if (opening.startsWith("[Woken by ")) {
            const reason=opening.slice(10);
            text=reason.startsWith("my queue") ? "Woke up for my queue" : reason.startsWith("what resolved") ? "Woke up when something finished"
                : reason.startsWith("something worth sharing") ? "Woke up with something to share" : "Woke up on my own";
        } else if (/^Codex (replied to (your message|\d+ queued messages)|(wakeup failed|turn stalled|wakeup produced no reply)( for \d+ queued messages)?)\.(\s|$)/.test(opening)) text="Codex check-in";
        else if (opening.startsWith("Current standing instructions for ")) {
            const name=opening.slice(34).split(/[:\n]/,1)[0].trim();
            text=!name ? "A helper's run" : name.toLowerCase().endsWith("helper") ? name : "Helper: "+name;
        }
    } else throw new Error("Unknown presentation kind: "+input.kind);
    return {sections:[{id:"copy",rows:[{id:input.kind,title:text}]}]};
}
