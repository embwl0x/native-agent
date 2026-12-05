/* NativeAgent ability
{"id":"weather","kind":"ability","version":1,
 "reach":{"capabilities":["network_public"],"hosts":["geocoding-api.open-meteo.com","api.open-meteo.com"]},
 "face":{"page":"web","action":"weather.forecast"},
 "record":{"description":"Read current weather and daily temperature high/low, rain chance, wind, sunrise and sunset from Open-Meteo. Pass place for a city or postal code, qualified by state or country when needed. With place omitted, location.read checks for a device fix or a saved home place. day: a Mac-local date word or yyyy-MM-dd (default today at the forecast location). Explicit days can use up to 8 days of archived forecasts or the next 16 forecast days. days: 1–16 daily forecasts starting at day, in one read (a week is days:7). hours: optional 1–24 hourly forecasts, from now today or midnight on another day. Units follow the Mac's locale (°F/mph for US).","actions":["location.read"],"inputSchema":{"type":"object","readOnly":true,"properties":{"place":{"type":"string"},"day":{"type":"string","format":"date"},"days":{"type":"integer"},"hours":{"type":"integer"}},"required":[],"additionalProperties":false}}}
*/
function run(input) {
    try { return forecast(input); }
    catch (error) {
        if (error.name !== "AppError" || error.stopped || error.reason === "cancelled" || !error.receipt) throw error;
        return error.receipt;
    }
}
function forecast(input) {
    const text = v => ["string", "number", "boolean"].includes(typeof v) ? String(v) : "";
    const fail = (reason, detail) => ({status:"failed", reason, detail});
    const object = v => v !== null && typeof v === "object" && !Array.isArray(v);
    let place = text(input.place).trim(); const hours = input.hours === undefined ? 0 : input.hours;
    if (input.hours !== undefined && (!Number.isInteger(hours) || hours < 1 || hours > 24)) return fail("invalid_hours", "hours must be an integer from 1 to 24, or omitted for a daily forecast.");
    const day = text(input.day).trim(), days = input.days === undefined ? 1 : input.days;
    if (day && !/^\d{4}-\d{2}-\d{2}$/.test(day)) return fail("invalid_day", "day must be a local date word or yyyy-MM-dd.");
    if (!Number.isInteger(days) || days < 1 || days > 16) return fail("invalid_days", "days must be an integer from 1 to 16, ending within 16 days of today.");
    function fetch(address, query) {
        const params = Object.keys(query).sort().map(k => encodeURIComponent(k) + "=" + encodeURIComponent(query[k])).join("&");
        const reply = host.fetch({url:address + "?" + params});
        let result;
        try { result = JSON.parse(reply.body); } catch (_) {}
        return object(result) && result.error !== true ? result
            : fail("forecast_unavailable", "Open-Meteo returned no usable weather data. Check the service status before retrying.");
    }
    const located = values => text(values.latitude).trim() && text(values.longitude).trim() && Number.isFinite(+values.latitude) && Number.isFinite(+values.longitude) && +values.latitude >= -90 && +values.latitude <= 90 && +values.longitude >= -180 && +values.longitude <= 180;
    let location = {}, locationSource = "GeoNames";
    if (!place) {
        const fix = app.location.read();
        if (object(fix) && fix.status === "ok" && located(fix)) {
            const minutes = Math.round(+fix.age_seconds / 60);
            location = fix; locationSource = text(fix.source) + ", fix " + (minutes < 120 ? minutes + " minutes" : Math.round(minutes / 60) + " hours") + " old";
        } else if (object(fix) && fix.status === "ok" && text(fix.home).trim()) {
            place = fix.home; locationSource = text(fix.source) + ", geocoded by GeoNames";
        } else {
            if (object(fix) && fix.status !== "ok") return fix;
            return {status:"unknown", reason:"location_unconfirmed", detail:"The location read supplied neither coordinates nor a saved home. Give args.place to choose the forecast location.", effects:"none"};
        }
    }
    if (place) {
        const geocoded = fetch("https://geocoding-api.open-meteo.com/v1/search", {name:place,count:"1"});
        if (geocoded.status === "refused" || geocoded.status === "failed") return geocoded;
        if (!Array.isArray(geocoded.results) || !object(geocoded.results[0]) || !located(geocoded.results[0])) return fail("place_not_found", "No forecast location matched args.place. Give a city with its state or country, or a postal code.");
        location = geocoded.results[0];
    }
    const us = host.measurementSystem === "us", query = {latitude:text(location.latitude),longitude:text(location.longitude),timezone:"auto",forecast_days:"16",
        temperature_unit:us ? "fahrenheit" : "celsius", wind_speed_unit:host.measurementSystem === "metric" ? "kmh" : "mph", precipitation_unit:us ? "inch" : "mm",
        current:"temperature_2m,apparent_temperature,weather_code,precipitation,wind_speed_10m", daily:"temperature_2m_max,temperature_2m_min,precipitation_probability_max,wind_speed_10m_max,sunrise,sunset"};
    if (day) query.past_days = "8";
    if (hours > 0) query.hourly = "temperature_2m,precipitation_probability,weather_code,wind_speed_10m";
    const result = fetch("https://api.open-meteo.com/v1/forecast", query), current = result.current, daily = result.daily, hourly = result.hourly;
    if (result.status === "refused" || result.status === "failed") return result;
    if (!object(current) || !object(daily) || !Array.isArray(daily.time) || !daily.time.length || hours > 0 && !(object(hourly) && Array.isArray(hourly.time))) return fail("forecast_unavailable", "Open-Meteo returned an incomplete forecast. No complete current and daily weather is available; check the service status before retrying.");
    const today = text(current.time).slice(0, 10), requested = day || today;
    const first = daily.time.indexOf(requested);
    if (first < 0) return {status:"unknown",reason:"weather_day_unavailable",detail:"Open-Meteo did not include " + requested + " in its forecast dates.",effects:"none"};
    if (first + days > daily.time.length) return fail("invalid_days", "days must be an integer from 1 to 16, ending within 16 days of today.");
    const slice = (series, from, count) => { for (const key of Object.keys(series)) if (Array.isArray(series[key])) series[key] = series[key].slice(from, from + count); };
    if (hours > 0) {
        const from = requested === today ? hourly.time.findIndex(t => t >= text(current.time).slice(0, 13) + ":00")
            : hourly.time.indexOf(requested + "T00:00");
        if (from < 0) return fail("forecast_unavailable", "Open-Meteo returned no hours for the requested day; check the service status before retrying.");
        slice(hourly, from, hours);
    }
    slice(daily, first, days);
    if (Number.isInteger(current.weather_code)) {
        const conditions = [["Clear sky",0],["Mainly clear",1],["Partly cloudy",2],["Overcast",3],["Fog",45,48],["Drizzle",51,53,55],["Freezing drizzle",56,57],["Rain",61,63,65],["Freezing rain",66,67],["Snow",71,73,75,77],["Rain showers",80,81,82],["Snow showers",85,86],["Thunderstorm",95,96,99]];
        const found = conditions.find(c => c.slice(1).includes(current.weather_code)); current.condition = found ? found[0] : "Unknown weather code";
    }
    return Object.assign(result, {status:"ok",source:"Open-Meteo · https://open-meteo.com/; location data: " + locationSource,location_source:locationSource,place:Object.assign({}, location, {timezone:result.timezone}),requested_day:daily.time[0],read_at:new Date().toISOString().replace(/\.\d{3}Z$/, "Z")});
}
