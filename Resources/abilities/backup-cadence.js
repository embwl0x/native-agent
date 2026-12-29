/* NativeAgent ability
{"id":"backup-cadence","kind":"ability","version":1,"reach":{"capabilities":[]},"face":{"page":"diagnostics"},"record":{"description":"Whether the next copy of me in iCloud Drive is due, from the time of the newest one: once a month. No files, scheduling or backup effects.","actions":[],"inputSchema":{"type":"object","readOnly":true,"properties":{"now":{"type":"number"},"newest":{"type":["number","null"]}},"required":["now","newest"],"additionalProperties":false}}}
*/
const DAYS_BETWEEN_COPIES = 30;

function run(input) {
    return input.newest === null || input.now - input.newest >= DAYS_BETWEEN_COPIES * 24 * 60 * 60;
}
