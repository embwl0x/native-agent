import Foundation
// Blueprint: | `AppActions+PaneContract.swift` | pane.show guide topics for reads, controls, until, work, placement, repair |

extension AppActions {
    static let paneContract: [AppAction.Topic] = [
        ("reads", """
        Reads. reads (at most 8, beside of's own) are read-only door actions, read once now in this turn, then again while the user has the view on screen or its \
        line in the card: on:[signals] (turn.ended, network.up, file.changed:<path>, …), every:seconds (5 or more). A face's input is {controls:{<row id>: what \
        the user moved}, contents:[the parts of a view in Make], reads:{<name>:{value,at,age,stale,past}|{error,at,age,stale,past}}, now}: age is seconds since it last read good; stale is \
        true once an every read misses 2.5 intervals or a re-read fails (error then sits beside the last good value and at), and a stale answer says \
        confirmed, the last time a read gave it; past is its recent good answers as they changed, [{at,age,value}] oldest first, at most 120 within the \
        hour. A resting line whose read fails or goes stale says so and gives no value; one whose subject is gone says that and is done. \
        E.g. code:"function face(i){const b=i.controls.budget??500,c=i.reads.clock;return {line:'Budget '+b,sections:[{id:'s',rows:[{id:'budget',title:'Budget',\
        control:{number:{value:b,min:0,max:2000,step:50}}},{id:'t',title:'Now',value:c.error??c.value.human}]},{id:'c',block:{kind:'chart',key:'plan',\
        chart:{mark:'line',x:'Month',y:'Spend',series:[{name:'Spend',points:[1,2,3].map(m=>[m,b*m])}]}}}]}}", reads:{clock:{action:"time.now",every:30}}.
        """),
        ("controls", """
        A fixed face can give blocks instead of sections. Each key names a section, {key,text} a document. A canvas gauge: {id:'g',block:\
        kit.draw.canvas(160,160,[kit.draw.ring({id:'b',value:b,max:2000,label:'Budget',text:kit.fmt.currency(b)})])}. Items with an id glide between \
        redraws. The face's columns (1-4) set sections side by side, a section's span widens one. A choice is control:{options:[{id,label}],selected} (four \
        or fewer draw as segments); a document is block:{kind:'document',key,format:'markdown'|'code'|'plain',text}; a picture, movie, file, web page or Make \
        piece is block:{kind:'view',key,view:{src}}. A control or ask gets the app's own Send, which brings the values here: leave that button out. Keep puts \
        the view in Make as a piece, live and the same one wherever it is open (make.add {pane:"<id>"} from your own hand); closed, a view is gone unless it was kept, and \
        one with of is kept where it lives. A tap can be the user's word to you: a row {id:'more',\
        title:'Details',ask:{label:'Explain this',tell:{topic:'disk'}}} draws a button, and any canvas item may carry ask:{tell?,label?}; the tap starts your \
        turn here with {pane,asked,tell,controls}. An item of the app's own drawn by of keeps its own buttons, which do what they do on its page.
        """),
        ("until", """
        Again. Each id is its own view. The same id again stands under the new reply, its old place keeping its last drawing, and what the user set in it \
        stands for every control the new design still has by id (settings names what stands and what starts fresh; reset:true starts all fresh). \
        close:true closes id, or every pane here. Ending: a view ends when its line says done, its last drawing kept; on the desktop it goes back unless the \
        user holds it or took it out; in the card once they have read it. until:"closed" stays past done. A deadline ("in 15 minutes", seconds to days, or \
        "at <ISO time with offset>") belongs to this showing alone; showing it again cancels it unless only the glass changes. Every answer says which.
        """),
        ("work", """
        Your work. A turn.record read reads this turn and hears its moves (leave out turn), and the line is done when the turn ends: reads:{work:{action:\
        "turn.record"}}, code:"function face(i){return {sections:[{id:'w',block:kit.draw.steps({id:'work',read:i.reads.work})}]}}" (the receipts, \
        never your say-so: a step is done only when its receipt says so); name a step in your own words with \
        step:"Reading the disks" beside any call (or each entry of a batch), and it is drawn by that name beside the action's own.
        """),
        ("placement", """
        Placing. A line in the card is the default for a watch. x and y are points from the main display's top-left, y down; a place opens it on the desktop in \
        the HUD, and Close puts it back. A view the user took out stays exactly where they put it. The answer carries room, as pane.room reads it, and frame, \
        that window as applied; a place or size not applied, since the user has locked the layout or has the pane in hand, comes back as held, and is never \
        applied later by itself. Glass. glass gives that window its own glass over the HUD's (hud.set glass), field by field: {tint?, clearness?}, tint #RRGGBB \
        or accent, good, warn or bad, clearness 0 (solid) to 0.7 (clear), today's black at 0.33; "default" gives it back the HUD's, and with none a re-show \
        keeps the pane's own. {view:"face", id, glass} changes only the glass, crossfading, nothing else touched. The words always read: past 0.33 their own \
        dark edge deepens with the clearness, and the glass drawn is darkened and made less clear as far as it must be for its words to keep 4.5:1, the \
        secondary words too, against that edge over a white desktop; the answer says what was drawn, the bare ground's contrast and the edged one. A clear \
        glass suits a glance; for tables and paragraphs I choose a more solid one. A colour never carries meaning alone: say it in words too.
        """),
        ("repair", """
        Trying. dry:true checks, reads and draws offscreen. widths:[320,640] instead of width draws that face at each \
        width in order (160–8000pt); pane.look {id,width,next:true} continues one. held_as names the design this turn. tried:<name> shows it with fresh reads, \
        other fields overriding it; since_tried says what changed. A fixed face refused as bad_face is held the same way: repair:{at, value} (at \
        a path a fault names, value null removing what is there; a list of them for several) mends it. Coming back. A view comes back live after a relaunch, \
        in the place it had, but one with a deadline or of a turn (a web address a turn of yours admitted is asked of browser.open again; one no turn admitted \
        stays refused until you show it again), or stays closed with why, to be shown again. A piece shown at a version: a version the user picked stands over it, \
        and the answer says what the window really shows.
        """)
    ]
}
