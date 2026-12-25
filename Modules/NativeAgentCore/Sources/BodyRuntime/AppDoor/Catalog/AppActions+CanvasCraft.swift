import Foundation
// Blueprint: | `AppActions+CanvasCraft.swift` | pane.show guide topics for interaction, canvas, paths, kit, chart |

extension AppActions {
    static let canvasCraft: [AppAction.Topic] = [
        ("interaction", """
        An item, a group too, may carry ask:{tell?,label?} with an id or label: the user's tap on it is their word to you, as a row's ask is. \
        What the user can touch. about:'spike', one short name on any item, row, block, status table row, timeline event, chart mark \
        or series (a shape is pressed on its paint, so give it a fill to be pressed inside; a series' about may be {name:x}, naming its points), and [the spike](about:spike) in any words but the pane's \
        title: pointing at one brings out everything with that name in the face, the rest of a drawing or chart receding; a click holds \
        it, and what the user holds is told you at the head of their next message, in Send and in pane.look. handle:{control:<a row's id>,\
        from:{x,y,value},to:{x,y,value}} on an item lets the user drag it along that line to set that row's number control (it needs min \
        and max), or turn it, handle:{control,turn:{cx,cy,from,to},values:[a,b]}, degrees; from and to are places in the item's own group, and only \
        the drag's direction and length count. It is the control itself, pane.set and its steps, no turn, so the row's keys name no set of \
        its own and the mark takes no ask, its own or its group's: \
        draw the item where the control's value puts it. onlyMarks:true on that row leaves it to its marks. All of it together: \
        code:"function face(i){const at=i.controls.limit??70,load=[[0,22],[4,31],[8,93],[12,48],[16,76],[20,35]],\
        n=load.filter(p=>p[1]>at).length,x=h=>20+h*24,y=v=>190-v*1.7;return {line:'[The spike](about:spike) came at 8:00; '+n+' readings are over '+at+'%.',\
        sections:[{id:'c',block:{kind:'canvas',key:'load',canvas:{width:520,height:200,items:[\
        {kind:'rect',id:'over',x:20,y:y(100),w:480,h:y(at)-y(100)+1,fill:'bad',opacity:0.1,label:'over the limit'},\
        {kind:'path',id:'curve',points:load.map(p=>[x(p[0]),y(p[1])]),smooth:true,stroke:'primary',line:2,label:'load'},\
        {kind:'ellipse',id:'peak',x:x(8)-5,y:y(93)-5,w:10,h:10,fill:'bad',label:'93% at 8:00',about:'spike'},\
        {kind:'line',id:'limit',x1:20,y1:y(at),x2:500,y2:y(at),stroke:'attention',line:2,label:'the limit',\
        handle:{control:'limit',from:{x:20,y:y(0),value:0},to:{x:20,y:y(100),value:100}}}]}}},\
        {id:'r',rows:[{id:'limit',title:'Limit',onlyMarks:true,control:{number:{value:at,min:0,max:100,step:5}}},\
        {id:'e8',title:'8:00',value:'93%',about:'spike'}]}]}}".
        """),
        ("canvas", """
        Craft for a canvas (the grammar is ability.save's; every field below is optional). Any item takes id, unique in its canvas: \
        when the face draws again, an item with the same id (or, with none, the same index and kind) springs from its old geometry \
        and colour to the new in about 0.35 s, a text whose one changed number differs rolls that number, other text cross-fades, \
        new items fade in and removed ones fade out. motion runs on the renderer with no model: {kind:'spin',period,about?:[x,y]} \
        turns once per period seconds, {kind:'pulse',period,low?} breathes its opacity, {kind:'march',speed} moves a dashed stroke \
        (units a second, -400 to 400), {kind:'sweep',period} runs a highlight along an arc, and {kind:'drift',period,x?,y?,scale?,\
        rotate?,opacity?,loop?} is the general one: the item travels to that state (moved x,y units, scaled and turned about its \
        centre, faded to opacity; at least one away from rest) and back on a smooth wave, or with loop:true one way at an even \
        pace, again and again (a float, \
        a bob, a breath, a shimmer under a clip, a dot running a track); at most 24 moving items, and all hold still under Reduce Motion.
        """),
        ("paths", """
        A path draws curves: after its first [x,y], a point [cx,cy,x,y] is a quadratic curve and [c1x,c1y,c2x,c2y,x,y] a \
        cubic one, and smooth:true runs one smooth curve through all its [x,y] points (closed:true loops it: a blob, a wave, a \
        drawn line chart). glow {radius,color?} haloes the item in its own paint, shadow {radius,x?,y?,color?}, blur, \
        blend plus|screen|multiply; a stroke takes dash [on,off,…]. A fill, stroke or color may be a gradient: \
        {linear:[colours],from?:[x,y],to?:[x,y]} (top to bottom by default), {radial:[…],at?,r?}, {angular:[…],at?,from?:degrees}, \
        2 to 8 colours with stops? and opacities? (0 to 1 each). Text takes mono (steady digits), design default|rounded|mono|serif, \
        tracking (-2 to 10), weight light|regular|medium|semibold|bold|heavy, and width (its box, in canvas units) with fit \
        'truncate' (the default: an ellipsis) or 'shrink' (smaller, down to 9, then an ellipsis), or lines (2 to 40): a paragraph, up \
        to 2000 characters, broken where it is drawn at the last space that fits, keeping its own line breaks, the last line \
        ending in an ellipsis if the words run on (shrunk first with fit 'shrink'), its lines one font line apart times leading (0.8 to 3), each aligned by anchor; at the top level every item \
        below it moves down by the lines it took and the canvas grows by them, so set a quote, a caption block or an explanation \
        without counting lines; the agent and VoiceOver read its words whole. \
        {kind:'group',items,x?,y?,scale?,rotate?,clip?:{kind:'rect'|'ellipse',x,y,w,h,r?,fade?:{from:[x,y],to:[x,y]}}} places, turns, \
        scales and clips its items as one (a clip's fade shows them fully at from and not at all at to; 4 deep; the 400 cap counts \
        what groups hold). A canvas may name stretch (canvas:{width,height,items,stretch}), an x inside its width: given a \
        wider section it widens there instead of sitting short, each top-level item at or right of it moving with the trailing \
        edge and a text or box that crosses it growing (a group moves as one by its own x, its items untouched). \
        A picture goes on a canvas as {kind:'image',x,y,w,h,src,r?,fit?:'contain'|'cover'}: src as a view's (a picture file, an \
        http(s) picture or a picture piece:<ref>), at most 24 a canvas, a quiet box while it loads and one saying why when it is \
        refused or failed; a movie, page or document is a view block, never a canvas image.
        """),
        ("kit", """
        The kit is pure and returns items: kit.draw.canvas(width,height,items,key?) is the block; \
        kit.draw.ring({id,value,max?,label?,sub?,text?,tone?,size?,read?}) a lit ring gauge; kit.draw.bar({id,value,max?,label?,text?,\
        tone?,width?,height?,read?}) a labelled meter; kit.draw.spark({id,points,width?,height?,tone?,min?,max?}) a smooth line over \
        an area that fades down and at its lit end; kit.draw.stat({id,value,label?,delta?,better?:'up'|'down',width?,read?}) a big \
        number (a long value shrinks to its width) with its label beneath as a caption and its coloured change (delta is a number, a string as given, or {value,\
        percent:true} with value a fraction); kit.draw.dot({tone,pulse?,x,y}) a status light; kit.draw.ticks({cx,cy,r,count,major?}) \
        a dial's marks; kit.draw.skeleton({width,height,lines?}) slow-breathing bars where something will be; each takes x and y \
        and keeps its words inside its own width. Whole blocks, laid out on the type scale for the width they are drawn at (width, \
        default 320): kit.draw.list({id,rows:[{label,value?,detail?,tone?,symbol?,about?}],width?,read?}) a labelled list with trailing \
        values that stretches at its middle (the other three keep their width); kit.draw.progress({id,rows:[{label,value,max?,text?,tone?,about?}],width?,read?}) labels over thin tracks; \
        kit.draw.tiles({id,tiles:[{label,value,delta?,better?,points?,tone?,read?,about?}],columns?,width?,read?}) a grid of stat tiles, \
        footnoted with the time of its read (or its oldest tile's), 'as of 3:27 PM' and never 'just now', an empty one saying \
        'Nothing yet' over it or the read's failure; \
        kit.draw.hero({id,value,label?,delta?,better?,points?,read?,width?}) one big number with its change and trace. Each is a \
        section's block as it is: {id:'d',block:kit.draw.list({id:'disks',rows})}. A ring, bar, stat or spark whose value (points) is null or undefined draws its \
        skeleton, so draw it before the read answers. Pass a ring, bar or stat its read (i.reads.<name>) and it says how fresh it \
        is in a footnote under it, in its label's secondary ink but regular (it adds about 18 to the piece's height): 'just now', or 'as of 3:27 PM' (an age drawn once would \
        go stale on screen, so the kit never says '2m ago'); a stale read dims its marks to half, never its words, with a warn dot, and a read that failed \
        with no answer shows the failure in its place. kit.fresh(read) gives that {text,stale,failed}. Numbers, written the way the user's language and region write them (shown here in English): \
        kit.fmt.number|percent(fraction)|bytes|duration(seconds), kit.fmt.compact(n) (1.7K, 47.6K, 3.2M, 1.1B), \
        kit.fmt.currency(n,{code?,compact?}) ($1,250, $47.6K), kit.fmt.signed(n,{percent?,digits?}) (+3, \u{2212}3, +9.6% of 0.096), \
        kit.fmt.delta(now,before,{better?}) {text,tone} (the change as a percent of before, good or bad by better); kit.scale(domain,\
        range), kit.clamp(value,low?,high?), kit.tone(value,{warn,bad}) answers primary, warn or bad, kit.type the type scale (large \
        26, title 17, body 13, callout 12, caption 11, footnote 10), kit.space the spacing (4, 8, 12, 16, 24, 32). What makes it \
        look finished: size the canvas in the points it shows (a chat is about 640 wide) so kit.type holds: a canvas shrinks to fit \
        a narrower section (never for its height: a tall one scrolls with its pane) and, without stretch, sits at its own size on \
        the section's leading edge in a wider one; a kit piece's x and y are canvas units; nothing read \
        smaller than 11, and words the user must read in primary or secondary, never tertiary; the number leads and its label is a \
        caption; the primary ink for the data (accent draws in it too: the house accent means only that I wait on the user), \
        good, warn and bad only for state; the family's own words draw a canvas in the same inks as the charts beside it: grid, \
        rule and track for the faint lines, calm and attention beside bad for state, series1 to series12 for the palette's \
        hues in order; spacing from kit.space on one left edge; glow only on \
        the one lit thing; mono for every number that changes; an id on everything that changes; a width on every text that could run long.
        """),
        ("chart", """
        {kind:"chart",key,chart:{mark:"line"|"bar"|"point"|"area"|"sector"|"cell",series:[{name,points:[[x,y]]}],x?,y?}}. Use 1–8 named series of 1–512 points, x all labels or all numbers, y numeric. \
        Chart: grid:false hides gridlines. legend:true shows the key, false hides it; omitted, lines get end labels or a key if tight. \
        ticks:{x?,y?} asks for 2–12 labels per axis (numeric x capped at that and one per 56pt, including its last). \
        marks: up to 6 references, {y} a dashed line across, {x} a line up (on either numeric line, control:'row id' lets the user drag its label to move that slider), \
        {from,to} a y band, {span:[x1,x2]} an x range, {at:[x,y],label} a callout dot. Each takes label and tone secondary \
        (default), accent, good, warn or bad. A point may be [x,y,low,high]: low to high is its uncertainty, drawn as a faint \
        band of the series' ink around its line or points, broken where a point has none (or bind:{x?,y,low,high}, a row whose \
        low lies above its high drawing none and named among the misses); not on bars, sectors, cells or stacked areas. One \
        series draws in the primary ink, several (and a ring's parts) each in its own hue, none a status colour; a series' \
        ink:1-12 picks its place in that palette (never a hex; not on a sector or cell chart), highlight:'<series name>' keeps \
        that one in its hue and steps every other back to grey, each keeping its dash; multiples:true draws each series of a \
        line or point chart as its own small chart, all on one y and x scale, each with the chart's lines, bands and ranges (no \
        callout, ticks or legend; a bar or area chart takes none, since an older phone would stack them); link:'<word>' shares \
        the pointer: it rests on the nearest x the chart holds, and every chart in the face naming the same link shows its \
        values at that same x, or says it has none there. Several bar or area series stack; stack:'grouped' sets bars side by side, stack:'normalized' draws \
        shares of 100% (stack needs several series). mark:'sector' is parts of a whole: one series of up to 12 [label,value] \
        points, a ring with its total in the middle (y names it); mark:'cell' is a heat grid: each series a row named on the leading edge, each point a square cell \
        at its own x, shaded by its y from quiet to full in one hue; neither takes \
        marks. Then look at it with pane.look and fix what reads badly
        """)
    ]
}
