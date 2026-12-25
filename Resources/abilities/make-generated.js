/* NativeAgent ability
{"id":"make-generated","kind":"ability","version":1,
 "reach":{"capabilities":[]},
 "record":{"description":"Put the pictures an image run made on the Make shelf with make.add, keeping their prompt, model and requested ref, and say of each picture whether it is on the shelf, kept only as its file, or not made.","actions":["make.add"],"inputSchema":{"type":"object","required":["generated","prompt","ref"]}}}
*/
function run(input) {
    const response = input.generated;
    if (!Array.isArray(response.images)) return response;
    const result = Object.assign({},response);
    let ref = input.ref;
    const pictures = [], kept = [], filed = [], missing = [];
    for (const image of response.images) {
        if (!image || typeof image.path !== "string") continue;
        const args = {path:image.path,prompt:input.prompt};
        if (ref !== null) args.ref = ref;
        if (typeof response.model === "string" && response.model !== "" && response.model !== "unknown") args.model = response.model;
        try {
            const added = app.make.add(args);
            ref = added.ref;
            if (added.earlier_like_this) result.earlier_like_this = added.earlier_like_this;
            const row = {made:true,on_shelf:true,ref:added.ref,version:added.version,path:image.path};
            pictures.push(row); kept.push(row);
        } catch (error) {
            if (error.name !== "AppError") throw error;
            const row = {made:true,on_shelf:false,path:image.path,why:error.message};
            pictures.push(row); filed.push(row);
        }
    }
    const failures = Array.isArray(response.failures) ? response.failures : [];
    for (const failure of failures) {
        if (!failure) continue;
        if (typeof failure.sourcePath === "string") {
            const row = {made:true,on_shelf:false,path:failure.sourcePath,why:failure.error};
            pictures.push(row); filed.push(row);
        } else if (typeof failure.index === "number") {
            const row = {made:false,why:failure.error};
            pictures.push(row); missing.push(row);
        }
    }
    const short = typeof response.requestedCount === "number" ? response.requestedCount - pictures.length : 0;
    const ended = failures.find(failure => failure && typeof failure.index !== "number" && typeof failure.sourcePath !== "string" && failure.error);
    const why = response.generationStopped === true ? "the run was stopped first" : ended ? ended.error :
        typeof response.error === "string" ? response.error : "the run ended without it";
    for (let n = 0; n < short; n++) {
        const row = {made:false,why};
        pictures.push(row); missing.push(row);
    }
    result.pictures = pictures;
    const lines = [];
    if (kept.length) {
        const versions = kept.map(row => row.version);
        lines.push("In Make as " + ref + (versions.length === 1 ? ", version " : ", versions ") + versions.join(", ") + ".");
    }
    for (const row of filed) lines.push("Kept only as " + row.path + ", not in Make: " + row.why);
    if (missing.length) lines.push(missing.length + (missing.length === 1 ? " picture was" : " pictures were") + " not made: " +
        [...new Set(missing.map(row => row.why))].join(" "));
    if (filed.length && result.status === "ok") result.status = "partial";
    const warned = Array.isArray(response.controlWarnings) && response.controlWarnings.length;
    if (warned && typeof response.message === "string") lines.push(response.message);
    result.message = lines.join("\n");
    return result;
}
