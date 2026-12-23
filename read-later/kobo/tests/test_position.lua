local T = require("helper")
local Position = require("readlater.position")

T.case("fraction is the top of the page, 1 only when finished", function()
    T.eq(Position.fraction(1, 100), 0)
    T.near(Position.fraction(51, 100), 0.5)
    T.near(Position.fraction(100, 100), 0.99)
    T.eq(Position.fraction(100, 100, true), 1)
    T.eq(Position.fraction(3, 10, true), 1)
    T.truthy(Position.fraction(1, 1) < 1)
    T.truthy(Position.fraction(500, 100) < 1, "a page past the end is still not 1")
end)

T.case("fraction with nonsense input", function()
    T.eq(Position.fraction(nil, 100), 0)
    T.eq(Position.fraction(5, nil), 0)
    T.eq(Position.fraction(5, 0), 0)
    T.eq(Position.fraction(0, 10), 0)
end)

T.case("page holds the fraction", function()
    T.eq(Position.page(0, 100), 1)
    T.eq(Position.page(0.5, 100), 51)
    T.eq(Position.page(0.505, 100), 51)
    T.eq(Position.page(0.999, 100), 100)
    T.eq(Position.page(1, 100), 100)
    T.eq(Position.page(1.5, 100), 100)
    T.eq(Position.page(-0.2, 100), 1)
    T.eq(Position.page(nil, 100), 1)
    T.eq(Position.page(0.5, nil), 1)
    T.eq(Position.page(0 / 0, 10), 1)
end)

T.case("every page survives fraction and back, also rounded by Obsidian", function()
    for _, pages in ipairs({ 1, 2, 3, 7, 10, 99, 100, 333, 1000, 4321 }) do
        for page = 1, pages do
            local f = Position.fraction(page, pages)
            T.eq(Position.page(f, pages), page, "pages " .. pages)
            -- Obsidian may keep fewer digits.
            local rounded = math.floor(f * 1e6 + 0.5) / 1e6
            T.eq(Position.page(rounded, pages), page, "rounded, pages " .. pages)
        end
    end
end)

T.case("decide: nothing moved", function()
    T.eq(Position.decide{ base = 0.5, here = 0.5, there = 0.5, pages = 100 }, "none")
    T.eq(Position.decide{ base = 0.5, here = 0.505, there = 0.5049, pages = 100 }, "none",
        "both still on the agreed page")
    T.eq(Position.decide{ base = 0.5, here = 0.5, there = 0.499999, pages = 100 }, "none",
        "the agreed value as Obsidian rounded it")
    local d, agreed = Position.decide{ base = nil, here = 0, there = nil, pages = 100 }
    T.eq(d, "none")
    T.eq(agreed, nil)
end)

T.case("decide: only one moved wins, also backwards", function()
    local d, v = Position.decide{ base = 0.5, here = 0.7, there = 0.5, pages = 100 }
    T.eq(d, "send")
    T.eq(v, 0.7)
    d, v = Position.decide{ base = 0.5, here = 0.2, there = 0.5, pages = 100 }
    T.eq(d, "send", "backwards on the device")
    d, v = Position.decide{ base = 0.5, here = 0.5, there = 0.8, pages = 100 }
    T.eq(d, "take")
    T.eq(v, 0.8)
    T.eq(Position.decide{ base = 0.5, here = 0.5, there = 0.1, pages = 100 }, "take", "backwards in Obsidian")
end)

T.case("decide: exactly one page counts as moved", function()
    T.eq(Position.decide{ base = 0.5, here = 0.51, there = 0.5, pages = 100 }, "send")
    T.eq(Position.decide{ base = 0.5, here = 0.5, there = 0.49, pages = 100 }, "take")
end)

T.case("decide: nil base, moved means past the first page", function()
    T.eq(Position.decide{ here = 0.3, there = nil, pages = 10 }, "send")
    T.eq(Position.decide{ here = 0, there = 0.3, pages = 10 }, "take")
    T.eq(Position.decide{ here = 0.05, there = 0.05, pages = 10 }, "none")
end)

T.case("decide: both moved, the more recent wins", function()
    T.eq(Position.decide{ base = 0.2, here = 0.4, there = 0.6, pages = 100, here_time = 200, there_time = 100 }, "send")
    T.eq(Position.decide{ base = 0.2, here = 0.6, there = 0.4, pages = 100, here_time = 100, there_time = 200 }, "take",
        "the more recent wins even when it is behind")
end)

T.case("decide: both moved, unknown times, the further wins", function()
    T.eq(Position.decide{ base = 0.2, here = 0.4, there = 0.6, pages = 100 }, "take")
    T.eq(Position.decide{ base = 0.2, here = 0.6, there = 0.4, pages = 100, here_time = 5 }, "send")
    T.eq(Position.decide{ base = 0.2, here = 0.6, there = 0.4, pages = 100, here_time = 5, there_time = 5 }, "send",
        "equal times cannot be compared")
    T.eq(Position.decide{ base = 0.5, here = 0.1, there = 0.2, pages = 100 }, "take", "both went back")
end)

T.case("decide: both moved to the same page", function()
    local d, v = Position.decide{ base = 0.2, here = 0.6, there = 0.605, pages = 100 }
    T.eq(d, "none")
    T.eq(v, 0.605)
end)

T.case("decide: the device position unknown never sends", function()
    T.eq(Position.decide{ base = 0.2, here = nil, there = 0.2, pages = 100 }, "none")
    T.eq(Position.decide{ base = 0.2, here = nil, there = 0.8, pages = 100 }, "take")
end)

T.case("decide: Obsidian without a position counts as 0", function()
    T.eq(Position.decide{ base = nil, here = 0.5, there = nil, pages = 100 }, "send")
    T.eq(Position.decide{ base = 0.5, here = 0.5, there = nil, pages = 100 }, "take")
end)

T.case("decide: finished on the device", function()
    T.eq(Position.decide{ base = 0.98, here = 1, there = 0.98, pages = 50 }, "send")
end)

T.case("decide: pages count, not distance (a short book)", function()
    -- Two pages; Obsidian's 0.25 is in page 1. Turning to page 2 (0.5) is a
    -- move although it is less than a page's width from 0.25.
    local d, v = Position.decide{ base = 0.25, here = 0.5, there = 0.25, pages = 2 }
    T.eq(d, "send")
    T.eq(v, 0.5)
    T.eq(Position.decide{ base = 0.25, here = 0, there = 0.25, pages = 2 }, "none", "page 1 is where 0.25 is")
    T.eq(Position.decide{ base = 0.25, here = 0, there = 0.3, pages = 2 }, "none", "Obsidian moved inside page 1")
    T.eq(Position.decide{ base = 0.25, here = 0, there = 0.6, pages = 2 }, "take")
    -- One page: only finishing is a move.
    T.eq(Position.decide{ base = 0, here = 0, there = 0.7, pages = 1 }, "none")
    T.eq(Position.decide{ base = 0, here = 1, there = 0, pages = 1 }, "send")
end)

T.case("decide: finished in Obsidian opens the last page and does not bounce", function()
    local pages = 50
    local d, agreed = Position.decide{ base = 0.5, here = 0.5, there = 1, pages = pages }
    T.eq(d, "take")
    T.eq(agreed, 1)
    -- The device now shows the last page, which is not "finished".
    local here = Position.fraction(Position.page(agreed, pages), pages)
    T.truthy(here < 1)
    T.eq(Position.decide{ base = agreed, here = here, there = 1, pages = pages }, "none")
    -- Already on the last page when Obsidian says finished: taken as agreed.
    T.eq(Position.decide{ base = 0.98, here = 0.98, there = 1, pages = pages }, "take")
    -- Finished here later: Obsidian has 1 already.
    T.eq(Position.decide{ base = 1, here = 1, there = 1, pages = pages }, "none")
    -- Finished here, the last page there, both since the agreed place.
    T.eq(Position.decide{ base = 0.5, here = 1, there = 0.98, pages = pages }, "send")
end)

T.case("decide: unknown page count uses a small step", function()
    T.eq(Position.decide{ base = 0.5, here = 0.52, there = 0.5 }, "send")
    T.eq(Position.decide{ base = 0.5, here = 0.505, there = 0.5 }, "none")
end)

T.case("send then take back is stable", function()
    for _, pages in ipairs({ 3, 10, 250, 1999 }) do
        for _, page in ipairs({ 1, 2, math.floor(pages / 2), pages }) do
            local here = Position.fraction(page, pages)
            local d, agreed = Position.decide{ base = nil, here = here, there = 0, pages = pages }
            if page > 1 then
                T.eq(d, "send")
            end
            -- Obsidian stores it (maybe rounded) and gives it back.
            local back = math.floor(here * 1e6 + 0.5) / 1e6
            local d2 = Position.decide{ base = agreed or here, here = here, there = back, pages = pages }
            T.eq(d2, "none", "pages " .. pages .. " page " .. page)
            T.eq(Position.page(back, pages), page)
        end
    end
end)

T.case("take then send back is stable", function()
    local pages = 120
    local there = 0.437
    local d, agreed = Position.decide{ base = 0.1, here = 0.1, there = there, pages = pages }
    T.eq(d, "take")
    local page = Position.page(agreed, pages)
    local here = Position.fraction(page, pages)
    -- The device now shows that page; its top is a little before there.
    T.eq(Position.decide{ base = agreed, here = here, there = there, pages = pages }, "none")
end)
