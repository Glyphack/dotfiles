-- The bench itself works: KOReader starts, the scenario runs, a book opens.
-- bench: timeout=60
local B = ...
B.check(B.fm(), "the file manager is up")
local html = B.docs .. "/hello.html"
B.write_file(html, "<html><body><h1>Hello</h1><p>Hello from the bench.</p></body></html>")
local ui = B.open(html)
B.fact("pages", ui.document:getPageCount())
B.fact("benchdriver_main_runs", B.state.main_runs)
B.screenshot("smoke")
B.close()
B.check(B.sidecar_file(html), "a sidecar was written on close")
B.log("done")
