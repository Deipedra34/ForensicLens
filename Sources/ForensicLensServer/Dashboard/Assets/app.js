// The review dashboard. Everything it shows from a file, a note or a
// detector goes in through textContent, never as HTML; the page's security
// policy makes the browser refuse anything else.

document.getElementById("view").textContent = "Loading...";
