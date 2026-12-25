/* NativeAgent ability
{
  "id": "today-readout", "kind": "ability", "version": 1,
  "reach": {"capabilities": [], "readPaths": [], "hosts": [], "apps": []},
  "face": {"projection":true},
  "record": {
    "description": "Draw Today from current news: the answers they haven't read, what changed, then their day with what they said they'd do, and what they are counting on with what ended or broke it; the agent's own day folds into one row, and named source gaps close it.",
    "actions": [], "inputSchema": {"type": "object",
      "required": ["day","plans","moments","dream","nextDream","toward","intentions","own","conversations","builders","news","endings",
        "clusters","keys","waiting","hour"]}
  }
}
*/
const readable = source => ["available","partial"].includes(source.state);
const iso = at => Number.isFinite(at) ? new Date(at*1000).toISOString() : undefined;
const counted = n => ["none","one","two","three","four","five","six","seven","eight","nine","ten"][n] || String(n);
const capital = text => { const parts=kit.graphemes(text); return parts.length ? parts[0].toUpperCase()+parts.slice(1).join("") : text; };
function run(input) {
    const {plain} = kit, own = ["dream_cycle","rem_cycle"], dreamt = readable(input.dream) && input.dream.title;
    const news = part => {
        const told=input.news[part].rows.filter(n=>!(dreamt && !n.failed && own.includes(n.source)));
        return {rows:told,more:input.news[part].more};
    };
    const changed=news("changed");
    changed.rows=[...changed.rows,...input.endings.rows].sort((a,b)=>
        (b.priority || 0)-(a.priority || 0) || Number(b.failed)-Number(a.failed) || (b.at || 0)-(a.at || 0));
    const did=[], ahead=[], row=(id,title,detail,sources,at,more={})=>({id,title,detail:detail || undefined,sources,at,...more});
    const first=rows=>Math.min(...rows.map(r=>r.at).filter(Number.isFinite));
    if (dreamt) {
        const head=plain(input.dream.title).replace(/\.$/,""), tail=plain(input.dream.mood || "").replace(/\.$/,"");
        did.push(row("dream","I dreamed",kit.bounded(head+"."+(tail ? " "+capital(tail)+"." : ""),180),["dream"],input.dream.at,{short:"dreamed"}));
    }
    const moments=readable(input.moments) ? input.moments.rows.slice().sort((a,b)=>a.at-b.at) : [];
    if (moments.length) {
        const kept="kept "+counted(input.moments.total)+" "+(input.moments.total===1 ? "moment" : "moments");
        did.push(row("kept","I "+kept,"",[],Number.isFinite(input.moments.firstAt) ? input.moments.firstAt : first(moments),
            {short:kept,quotes:moments.slice(-6).map(m=>"“"+m.quote+"”")}));
    }
    const talks=input.conversations.slice().sort((a,b)=>b.end-a.end), works=input.builders.slice().sort((a,b)=>b.at-a.at);
    const conversations=n=>capital(counted(n))+" "+(n===1 ? "conversation" : "conversations");
    if (talks.length) {
        const places=[...new Set(talks.map(c=>c.surface))].sort().join(" and ");
        did.push(row("talked","Talked with you",conversations(talks.length)+(places ? ", on "+places : "")+".",talks.map(c=>c.key),first(talks),
            {short:"talked with you"}));
    }
    if (works.length) {
        const names=[...new Set(works.map(b=>b.agent))].sort().join(" and ");
        did.push(row("worked","I worked with "+names,conversations(new Set(works.map(b=>b.session)).size)+".",works.map(b=>b.key),first(works),
            {short:"worked with "+names}));
    }
    for (const o of input.own) {
        const words=plain(o.words), title=plain(o.title), left={
            found:["I found out",words,"found something out"],
            made:o.missing ? [title,words,"worked on "+title] : ["I made "+words,title,"made "+words],
            can:["I can now "+(kit.graphemes(words)[0] || "").toLowerCase()+kit.graphemes(words).slice(1).join(""),title,"learned to do something new"]
        }[o.kind];
        did.push(row(o.key,left[0],left[1],[o.key],o.at,{short:left[2],results:o.results}));
    }
    did.sort((a,b)=>a.at-b.at);
    const night=input.nextDream;
    if (night.state==="available" && Number.isFinite(night.at)) {
        const dreams=night.dream.state==="off" ? " Dreams are off."
            : night.dream.state==="unavailable" ? " Dream setting unavailable: "+night.dream.reason : "";
        ahead.push(row("nextDream","Next night check",night.reason+dreams,["nextDream"],night.at));
    }
    if (input.toward.state==="available") {
        const t=input.toward, waits=t.started || t.sourceKind==="peerReply";
        const part=t.hour<12 ? "morning" : t.hour<17 ? "afternoon" : t.hour<21 ? "evening" : "night";
        if (waits || t.sourceKind==="statedPlan") {
            ahead.push(row("facing",waits ? "Waiting on "+(t.started ? t.label : capital(t.label)) : capital(t.label),t.started ? "Since "+t.started
                : t.past ? "Still waiting" : t.today ? "This "+part : t.tomorrow ? "Tomorrow "+part : t.weekday+" "+part,["facing"],
                t.started ? undefined : t.at));
        }
    }
    const intentions=input.intentions.state==="available" ? input.intentions.rows : [];
    intentions.slice().sort((a,b)=>a.at-b.at || a.key.localeCompare(b.key)).slice(0,5).forEach(i=>
        ahead.push(row(i.key,i.title || "Something I mean to do",i.time.startsWith("at ") ? "" : i.time,[i.key],i.at)));
    ahead.sort((a,b)=>(a.at || Infinity)-(b.at || Infinity));
    return {asked:news("asked"),changed,did,ahead};
}
const foldedRows=(id,title,rows)=>({id,title,tone:"quiet",rows});
function face(input) {
    const today=run(input), sections=[], open=key=>(input.keys[key] || {}).open;
    const told=n=>({id:n.key,title:n.title || "A note I left you",detail:n.detail || undefined,value:n.count>1 ? String(n.count) : undefined,
        at:iso(n.at),tone:n.failed ? "failed" : undefined,open:open(n.key)});
    function newsSection(id,title,part) {
        if (!part.rows.length) return;
        const rows=part.rows.slice(0,6).map(told), rest=part.rows.slice(6).map(told);
        if (part.more>0) rest.push({id:id+":older",title:"And "+part.more+" older",tone:"quiet"});
        if (rest.length) rows.push(foldedRows(id+":more","And "+(part.rows.length-6+part.more)+" more",rest));
        sections.push({id,title,style:"list",rows});
    }
    newsSection("asked","Answers you haven't read",today.asked);
    newsSection("changed","What changed",today.changed);
    sections.push(...yourDay(input.day,input.plans.filter(p=>p.dated),open));
    const counting=input.plans.filter(p=>!p.dated).map(p=>planRow(p,open));
    if (counting.length) sections.push({id:"counting",title:"What you're counting on",style:"list",rows:counting});
    const mine=r=>{
        const key=r.sources.find(open);
        return {id:key || r.id,title:r.title,detail:r.detail,at:iso(r.at),open:key ? open(key) : undefined,
            rows:r.results && r.results.length ? r.results.map(told) :
                r.quotes ? r.quotes.map((title,i)=>({id:"kept:"+i,title,tone:"quiet"})) : undefined};
    };
    const own=today.did.map(mine);
    if (today.ahead.length) own.push({id:"own:ahead",title:"Ahead of me",rows:today.ahead.map(mine)});
    if (own.length) {
        const did=today.did.map(r=>r.short), last=did.pop();
        const line=last ? "I "+(did.length ? did.join(", ")+" and " : "")+last+"." : "Quiet so far.";
        sections.push({id:"did",style:"list",rows:[{id:"own",title:"My day",detail:line,tone:"quiet",rows:own}]});
    }
    const gaps=input.availability ? input.availability.unavailable.slice() : [];
    for (const [field,label] of [["moments","Memory"],["dream","Dream"],["nextDream","Dream schedule"],["toward","Direction"],["intentions","Intentions"]]) {
        const source=input[field];
        if (["unavailable","partial"].includes(source.state)) {
            gaps.push(label+(source.state==="partial" ? " is only partly readable." : " can't be read right now.")+(source.reason ? " "+source.reason : ""));
        }
    }
    const unread=[...new Set(gaps)].slice(0,100).map((title,i)=>({id:"source-gap:"+i,title,tone:"quiet"}));
    if (unread.length) sections.push({id:"gaps",title:"What I couldn't read",style:"list",rows:unread});
    sections.push({id:"queues",style:"flow",rows:[
        {id:"approvals",title:"Approvals and past decisions",open:open("approvals")},
        {id:"inbox",title:"Every note I've left you",open:open("inbox")},
        {id:"rem",title:"Growth proposals",open:open("rem")}
    ]});
    return {title:"Today",line:pageLine(input,today),sections};
}
const planTone={ended:"done",broken:"attention"};
const planRow=(plan,open)=>({id:plan.key,title:plan.title,detail:plan.said || undefined,tone:planTone[plan.state],
    at:plan.allDay ? undefined : iso(plan.at),open:open(plan.key)});
function yourDay(day,plans,open) {
    const lineRow=line=>{
        const state=line.phase==="canceled" ? "Canceled" : line.phase==="ongoing" ? "Now" : line.overdue ? "Overdue" : "";
        const detail=[state,line.allDay ? "All day" : "",line.place].filter(Boolean).join(" · ");
        return {id:line.key,title:line.title,detail:detail || undefined,at:line.allDay ? undefined : iso(line.at),open:open(line.key)};
    };
    const byTime=(a,b)=>a.at===b.at ? 0 : a.at===undefined ? 1 : b.at===undefined ? -1 : a.at<b.at ? -1 : 1;
    const rest=[...day.events.slice(day.leading).map(lineRow),...day.reminders.map(lineRow),
        ...plans.filter(p=>p.state!=="ended").map(p=>planRow(p,open))].sort(byTime);
    const active=[...day.events.slice(0,day.leading).map(lineRow),...rest];
    const closed=[...day.closed.map(lineRow),...plans.filter(p=>p.state==="ended").map(p=>planRow(p,open))];
    const rows=active.slice(0,20);
    if (day.overdue>0) rows.push({id:"day:overdue",title:day.overdue+(day.overdue===1 ? " reminder is overdue" : " reminders are overdue"),tone:"attention"});
    if (!rows.length && !closed.length) return [];
    const sections=[{id:"day",title:"Your day",style:"timeline",rows}];
    let room=256-rows.length;
    function group(id,items,title) {
        for (let i=0;i<items.length;) {
            if (room<2) {
                sections.push({id:"day:"+sections.length,style:"timeline",rows:[]});
                room=256;
            }
            const chunk=items.slice(i,i+room-1);
            sections[sections.length-1].rows.push(foldedRows(i ? id+":"+i : id,title(chunk),chunk));
            room-=chunk.length+1;
            i+=chunk.length;
        }
    }
    group("day:more",active.slice(20),part=>"And "+part.length+" more today");
    const canceled=day.closed.filter(line=>line.phase==="canceled").length;
    const label=!canceled ? "Ended" : canceled===closed.length ? "Canceled" : "Ended or canceled";
    group("day:closed",closed,part=>label+" ("+part.length+")");
    return sections;
}
function pageLine(input,today) {
    const things=n=>capital(counted(n))+" "+(n===1 ? "thing" : "things"), said=[];
    const failed=today.changed.rows.filter(n=>n.failed).length;
    const asked=today.asked.rows.length+today.asked.more, changed=today.changed.rows.length+today.changed.more;
    if (input.waiting.count>0) said.push(things(input.waiting.count)+(input.waiting.count===1 ? " is" : " are")+" waiting on you.");
    if (failed) said.push(things(failed)+" went wrong.");
    else if (asked) said.push(capital(counted(asked))+" "+(asked===1 ? "answer" : "answers")+" you haven't read.");
    else if (changed) said.push(things(changed)+" changed.");
    if (said.length) return said.join(" ");
    if (!input.waiting.readable || input.news.state!=="available" || input.endings.state!=="available") return "I can't see everything right now.";
    const part=input.hour<12 ? "morning" : input.hour<17 ? "afternoon" : input.hour<21 ? "evening" : "night";
    return "You're all caught up. Have a good "+part+".";
}
