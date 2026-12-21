import Foundation
// Blueprint: | `AppActions+CompositionCraft.swift` | The compositions guide pane.show's guide carries first: stat (with its tone and better way), gauge (its forms, zones' names and target), status table and timeline (its tones, spans and newest) blocks the agent fills with data, the kit calls that return them, binding their fields by name into the view's reads (a read's past among them, for a stat's trace or a chart's line), how a stale or unresolved bind shows, one whole example, where charts and the kit's ready blocks take over, and the view block that shows any source of pixels (its src, frame, admission, live page session, sound and limits) |

extension AppActions {
    static let compositionCraft = """
        Compositions are finished parts: you fill data, the renderer lays it out on the house type, inks and motion, so a common \
        view needs no code. Each is a section's block: {kind:'stat',key,stat:{label?,value?,unit?,delta?,since?,digits?,trace?,tone?,better?}} one \
        number or short value that leads, with its unit and a signed change since some point, and trace, up to 120 numbers oldest \
        first, drawn beneath once it holds three as a line scaled to its own lowest and highest (one you give or bind wins; else a \
        stat that binds its value to a read's value traces that read's past, and a number your code computes traces its own values \
        as the pane draws); tone good|warn|bad colours the figure and its trace by state, better up|down says which way the change \
        is good, so the change reads green or red; {kind:'gauge',key,gauge:{label?,value?,min?,max,unit?,digits?,warn?,critical?,\
        low_is_bad?,target?,form?,zones?}} a drawn instrument: form dial (the default, a three-quarter dial), ring (a full ring) or \
        bar (a bullet bar across the block); its value an arc or bar from min (nothing at min, full at max, a note when outside) in \
        the lead ink, amber when its exact value is at or past warn, red at or past critical (low_is_bad:true when lower is \
        worse); beside the track the warn zone a dashed line from warn to critical (or to the worse end) and the critical zone a \
        heavier solid one from critical to the worse end; under the figure its state word, the zone its exact value is in \
        (Normal, Warning, Critical, or your words: zones:{normal?,warn?,critical?}, each up to 24 characters, warn and critical \
        only with their line); target a marker across the track (a bullet's aim) with 'target' and its value printed on the gauge, said exactly as you gave it, so a label need not repeat it; a line or \
        target outside the range bound ends give is ignored and named among the misses; {kind:'table',key,table:{columns?:[label \
        header,value header],rows:[{label,value?,status?}]}} a status table, status calm (fine), trouble (a warning or an error) or \
        needsYou (only while it waits on the user): a trouble or needsYou value in its status colour with the status word \
        before it (the word alone where there is no value), a calm one plain; a numeric value column drawn with a quiet bar of \
        each row's magnitude in its own column (diverging from a zero rule when signs are mixed; on a narrow block the bars \
        narrow, then go, before a label or value is cut), a path \
        (whole to 1024 characters) as its file's name; {kind:'timeline',key,timeline:{events:[{time,words,end?,tone?}]}} events \
        in the order given, time an ISO 8601 instant (drawn as a short time), a clock time like 09:30, or words; when every time \
        is an instant, or every one a clock time, the newest is marked; tone good|warn|bad marks an event by weight (bad filled, \
        warn a heavy ring, good a calm ring); end makes it a span drawn as a bar on the timeline's window: the same kind as its \
        time (both instants or both clock times) and not before it, so a span never wraps past midnight, every span in one \
        timeline of one kind (one that breaks this is refused; a bound one draws no span for that event alone and is named among \
        the misses) (e.g. {time:'09:00',end:'10:30',words:'Backup',tone:'good'}). In code, kit.stat({key,label,…}), kit.gauge, kit.table and \
        kit.timeline return the same blocks. Bind instead of copying a value in: bind maps a field to a path into the view's reads, \
        reads.<name>.value.<key>…: a stat binds value, delta and trace, a gauge value, min, max and target, a table row its label, value and \
        status, a timeline event its time, words, end and tone. Each read also remembers: reads.<name>.past is its recent answers as they changed, [{at,age,value}] oldest \
        first (at most 120 within the hour), so a stat's bind.trace or a line, bar, area or point chart's series binds a line over time, \
        e.g. series:[{name:'CPU',bind:{y:'reads.cpu.past[].value.percent'}}] (x left out counts the answers in order, \
        oldest first; a bound x is all numbers or all words). In place of rows or events, a table or timeline takes them from one list with [] after the list's key, every \
        field from that same list (table:{bind:{label:'reads.disks.value[].name',value:'reads.disks.value[].free'}}), its first 40 \
        elements. A bound part draws again on CPU with each answer, eases to its new value, and says 'Stale, as of 3:27 PM' (the \
        last time its read confirmed it) when its read goes stale; a path that does not resolve shows that part's empty state (No \
        value, No rows, Nothing yet), never a guess, and the face's reading names the path and why, a list's misses by row. \
        E.g. pane.show {view:'face',id:'power',face:{sections:[{id:'b',block:{kind:'gauge',key:'battery',gauge:{label:\
        'Battery',max:100,unit:'%',bind:{value:'reads.mac.value.battery.percent'}}}}]},reads:{mac:{action:'mac.system_info',\
        every:60}}}. What they do not draw, draw as a chart (parts of a whole as a sector, a heat grid as cells, bars stacked or \
        grouped) or a canvas, where kit.draw.list, progress, tiles and hero are ready blocks. \
        Any source of pixels is a view block {kind:'view',key,view:{src,fit?,aspect?|height?,r?,caption?,alt?,controls?,loop?,\
        muted?,poster?,bind?:{src}}} (kit.view({key,src,…})), the section's whole width: src one string, a file on this Mac \
        (/path, ~/path or file://; a picture or movie draws as itself, any other file as Quick Look shows it), an http(s) address \
        (a picture or movie address as itself, any other as a live page the user scrolls and clicks) or piece:<ref> (piece:<ref>/<n> \
        one version) as Make shows it; bind:{src:'reads.<name>.value.<key>'} takes src from a string a read returns and draws \
        again when it moves: a path files.spotlight finds (reads.s.value.results.0), a folder's path and entry name from files.list \
        joined in code, 'piece:'+ref from make.read in code, an http(s) address a read holds. A screen capture (mac.look, \
        page.screenshot, browser.screenshot) is no source. aspect (0.2 to 5, default 1.6) or height (40 to 2000) \
        holds its frame before any pixel arrives; fit contain or cover; r its corners; alt what it shows, for VoiceOver and your \
        reading. A file shows only where the attachment fence lets one through, and an address only where browser.open \
        previewed through your door would open it with no card (where it would ask or refuse, the view is refused); a refused, \
        missing or failed source draws a quiet named state and your pane's words say what and why. A live page is its own \
        non-persistent session: not the user's logins, not the built-in browser's; it opens no new window, downloads nothing and \
        plays media only when the user starts it; pane.read gives what it is on now and why any source failed. A movie is muted \
        unless the user turns its sound up (muted:false still never starts by itself), loop repeats it, poster is a picture shown \
        until it plays. Both pause while unseen (pane covered or away, block scrolled out). Keep turns down a pane showing any source. \
        A face holds at most 12 views; a pane plays at most 4 live pages and movies, all your panes 8.
        """
}
