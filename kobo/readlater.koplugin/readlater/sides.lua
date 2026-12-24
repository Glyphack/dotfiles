--[[
The two ways to the articles in Obsidian, chosen in Settings > Sync with.
Both servers speak the same (server.lua). What differs between them is here
and nowhere else:

  id          what the setting `side` holds
  name        what it is called in the menu
  server      who answers the requests, in texts
  folder      the folder under KOReader's home folder for its EPUBs
  library     the file with its records, in the plugin's data folder
  books       the file with the record of highlights sent from books
  token_file  the text file the owner can put the address and the token in
              over USB
  paired      true when the server is a program on the owner's computer that
              the device is paired with (pair.lua): no token file and no
              typed token, and every request goes to the certificate kept
              at pairing
]]

local Sides = {}

-- The reading server on the owner's computer, on the network at home. It
-- applies every change to the vault at once, so nothing ever waits there.
Sides.computer = {
    id = "computer",
    name = "Computer",
    server = "The reading server on your computer",
    folder = "Read later",
    library = "computer.json",
    books = "computer-books.json",
    inbox = "computer-inbox",
    paired = true,
}

-- A server on the internet that keeps what the device sends until Obsidian
-- fetches it.
Sides.api = {
    id = "api",
    name = "API",
    server = "The API",
    folder = "Read later API",
    library = "api.json",
    books = "api-books.json",
    inbox = "api-inbox",
    token_file = "read-later-token.txt",
}

-- In the order Settings shows them; the first is the default.
Sides.LIST = { Sides.computer, Sides.api }

-- The folder of the kobo-readwise plugin, which can be on the same device.
-- Its articles are no books of the owner's either.
Sides.READWISE_FOLDER = "Readwise"

return Sides
