--[[
Reading position, pure: no KOReader, no clock, no files.

Obsidian keeps one number per article, its progress, from 0 to 1. The
device sends the fraction at the top of the page it shows, (page - 1) /
pages, and 1 only for a finished article, so a page never claims to be
the end. A fraction from Obsidian opens the page that holds it.

Which side wins is decided against the last value both sides agreed on
(the record's progress): a side "moved" when its value is on another page
of the device's book than the agreed one, or says the document is finished
(1) when the agreed one does not. Pages, not distance: in a book of two
pages the agreed value can sit anywhere in page 1, and turning to page 2
must still count. Only one moved: that one wins, also backwards (the owner
went back to reread). Both moved: the more recent one wins when both times
are known, otherwise the further one. Sending a value and fetching it back
gives the same page and "none", so a position never bounces; nor does a
article finished in Obsidian, which opens the last page here and stays
agreed.

Obsidian may round what it stores, so page() allows a hair of a page (Position.TOLERANCE) before it counts as the next page down.
]]

local Position = {}

-- Part of a page a fraction may fall short of a page's top and still
-- open that page (rounding in Obsidian or in floating point).
Position.TOLERANCE = 0.01

-- How far one side must move, as a fraction, when the page count is not
-- known: about a page of a 100 page document.
Position.UNKNOWN_STEP = 0.01

local function valid_pages(pages)
    return type(pages) == "number" and pages >= 1
end

-- The fraction to send for `page` of `pages`; 1 when finished.
function Position.fraction(page, pages, finished)
    if finished then
        return 1
    end
    if not valid_pages(pages) or type(page) ~= "number" then
        return 0
    end
    pages = math.floor(pages)
    page = math.max(1, math.min(math.floor(page), pages))
    return (page - 1) / pages
end

-- The page, 1 to pages, that holds `fraction`.
function Position.page(fraction, pages)
    if not valid_pages(pages) then
        return 1
    end
    pages = math.floor(pages)
    if type(fraction) ~= "number" or fraction ~= fraction then
        return 1
    end
    local page = math.floor(fraction * pages + Position.TOLERANCE) + 1
    return math.max(1, math.min(page, pages))
end

-- Whether a and b are different places: on different pages, or, when the
-- page count is not known, UNKNOWN_STEP apart. Position.page's tolerance
-- keeps a value sent and fetched back (or rounded by Obsidian) on its page.
local function apart(a, b, pages)
    if valid_pages(pages) then
        return Position.page(a, pages) ~= Position.page(b, pages)
    end
    return math.abs(a - b) >= Position.UNKNOWN_STEP * (1 - Position.TOLERANCE)
end

-- Whether `value` left the agreed `base` (0 before the first sync).
local function moved(value, base, pages)
    if value == nil then
        return false
    end
    base = base or 0
    -- The end is past the last page: finished, where the agreed value is not.
    return apart(value, base, pages) or (value >= 1 and base < 1)
end

--[[
Position.decide{ base, here, there, pages, here_time, there_time }
  base        the last agreed fraction, nil before the first sync of it
  here        the device's fraction, nil when it could not be read
  there       Obsidian's fraction, nil when it has none (counts as 0)
  pages       the device's page count, for what one page is
  here_time, there_time  when each side last moved (any comparable
              numbers, for example seconds), nil when unknown
Returns "send", "take" or "none", and the value both sides hold after
that step (here for send, there for take; for none the base, or there
when both moved to the same page), for the caller to keep as the new
agreed value. nil when nothing is agreed yet.
]]
function Position.decide(args)
    local base, here = args.base, args.here
    local there = args.there or 0
    local pages = args.pages
    local here_moved = moved(here, base, pages)
    local there_moved = moved(there, base, pages)
    if here_moved and not there_moved then
        return "send", here
    end
    if there_moved and not here_moved then
        return "take", there
    end
    if not here_moved then
        return "none", base
    end
    -- Both moved.
    if not apart(here, there, pages) and (here >= 1) == (there >= 1) then
        return "none", there
    end
    local ht, tt = args.here_time, args.there_time
    if type(ht) == "number" and type(tt) == "number" and ht ~= tt then
        if ht > tt then
            return "send", here
        end
        return "take", there
    end
    if here > there then
        return "send", here
    end
    return "take", there
end

return Position
