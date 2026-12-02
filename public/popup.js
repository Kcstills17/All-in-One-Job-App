// The server fills in "today" for new applications and steps; tell it this device's UTC offset so
// that's your date, not the server's (UTC is already tomorrow on a US evening).
document.cookie = `tz_offset=${new Date().getTimezoneOffset()}; path=/; max-age=31536000; samesite=lax`;
// The bookmarklet popup closes itself after a successful save (no inline scripts allowed).
const done = document.querySelector("[data-close-after]");
if (done) setTimeout(() => window.close(), Number(done.dataset.closeAfter));
