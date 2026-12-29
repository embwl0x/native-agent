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
        const rows=input.rows.map(r=>({id:r.key,title:face({...r,kind:"conversation"}).sections[0].rows[0].title}));
        const sections=[];
        for (let i=0;i<rows.length;i+=256) sections.push({id:"conversations:"+i,rows:rows.slice(i,i+256)});
        return {sections};
    }
    let text="";
    if (input.kind === "conversation") {
        if (input.wake !== undefined) {
            const reason=input.wake;
            text=reason.startsWith("my queue") ? "Woke up for my queue" : reason.startsWith("what resolved") ? "Woke up when something finished"
                : reason.startsWith("something worth sharing") ? "Woke up with something to share" : "Woke up on my own";
        } else if (input.codex) text="Codex check-in";
        else if (input.helper !== undefined) {
            const name=input.helper;
            text=!name ? "A helper's run" : name.toLowerCase().endsWith("helper") ? name : "Helper: "+name;
        }
    } else throw new Error("Unknown presentation kind: "+input.kind);
    return {sections:[{id:"copy",rows:[{id:input.kind,title:text}]}]};
}
