local T = require("helper")
local Context = require("readlater.context")

T.case("the sentence around a word, its paragraph only, white space collapsed", function()
    T.eq(Context.sentence("An earlier one. The committee ", "set", " a new\194\160date  for the vote. Then it left.\nMore."),
        "The committee set a new date for the vote.")
    T.eq(Context.sentence("A heading\n", "Set", " the table."), "Set the table.")
    T.eq(Context.sentence("One. Two ", "words", ""), "Two words", "the end of the text")
    T.eq(Context.sentence("", "words", ""), "", "nothing around it")
end)

T.case("a sentence ends at its mark with closing quotes, not at a decimal point or before a lowercase letter", function()
    T.eq(Context.sentence("He said \226\128\156no.\226\128\157 She ", "set", " it at 3.5 e.g. low, now! Yes."),
        "She set it at 3.5 e.g. low, now!")
    T.eq(Context.sentence("\228\189\160\229\165\189\227\128\130\230\136\145", "\228\187\172", "\229\142\187\227\128\130\229\165\189"),
        "\230\136\145\228\187\172\229\142\187\227\128\130")
end)

T.case("a passage that is a sentence, longer, or goes over an end has no context", function()
    T.eq(Context.sentence("One. ", "Measure before you cut.", " Two."), "")
    T.eq(Context.sentence("One. ", "Measure before you cut", ". Two."), "", "without its full stop")
    T.eq(Context.sentence("One ", "two. Three", " four."), "")
    T.eq(Context.sentence("One ", "two\nthree", " four."), "")
    T.eq(Context.sentence("He ", "left the room.", " Then."), "He left the room.", "the end of a sentence is inside it")
end)

T.case("alike: the same letters, or one inside the other; shared words are not enough", function()
    T.truthy(Context.alike("The committee set a date.", "The  committee set a date"))
    T.truthy(Context.alike("It\226\128\153s set[12] here.", "It's set here."))
    T.truthy(Context.alike("Dr. Smith set a date.", "Smith set a date."))
    T.truthy(Context.alike("", "Smith set a date."))
    T.truthy(Context.alike(nil, "Smith set a date."))
    T.falsy(Context.alike("The set of A is open.", "The set of B is open."))
end)

T.case("fit: the right one of equal words has the text of the context around it", function()
    local context = "The committee set a new date for the vote."
    T.eq(Context.fit(context, "set", "it went. The committee ", " a new date for the vote. And"), 1)
    T.truthy(Context.fit(context, "set", "they had ", " a table for the guests") < 0.5)
    T.eq(Context.fit("A set is a set of things.", "set", "a set is a ", " of things"), 1, "the second one in the sentence")
    T.eq(Context.fit(context, "other", "x", "y"), 0, "the passage is not in the context")
end)
