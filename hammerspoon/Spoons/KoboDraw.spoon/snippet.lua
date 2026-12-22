hs.loadSpoon("KoboDraw")
spoon.KoboDraw:run({
    hotkey = { { "cmd", "ctrl", "alt" }, "p" },
    hub = { export = os.getenv("HOME") .. "/Kobo notes" },
})
