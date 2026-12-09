-- Tests of runtime/library/blueprint_book.lua with stand-ins for the records of a blueprint library: which designs are put in which empty blueprints.
local blueprint_book = require("runtime.library.blueprint_book")

return function(check, assert_equal)
  -- A record of a blueprint, empty or holding a design.
  local function blueprint(design)
    local record = { valid = true, type = "blueprint", valid_for_write = true, label = nil, entities = design and { { tags = { lb_def = design } } } or nil }
    function record.is_blueprint_setup() return record.entities ~= nil end
    function record.get_blueprint_entities() return record.entities end
    function record.set_blueprint_entities(entities) record.entities = entities end
    function record.set_blueprint_tiles() end
    return record
  end
  local function book(label, children)
    local contents = {}
    for index, child in ipairs(children) do
      contents[index] = child
    end
    return { valid = true, type = "blueprint-book", label = label, valid_for_write = true, contents = contents }
  end
  local function stack_of(id)
    return {
      valid_for_read = true,
      is_blueprint_setup = function() return true end,
      get_blueprint_entities = function() return { { tags = { lb_def = id } } } end,
      get_blueprint_tiles = function() return {} end,
    }
  end
  local definitions = { a = { id = "a", name = "Alpha" }, b = { id = "b", name = "Beta" }, c = { id = "c", name = "Gamma" } }

  check("a design that is not in the book goes into an empty blueprint of it, and the ones that are there stay", function()
    local first, empty1, empty2 = blueprint("a"), blueprint(), blueprint()
    local library = { book("Linked Blueprints", { first, empty1, empty2 }) }
    local added, without = blueprint_book.sync(library, definitions, stack_of)
    assert_equal(added, 2, "two designs were added")
    assert_equal(without, 0, "all had a place")
    assert_equal(first.entities[1].tags.lb_def, "a", "the design that was there is left")
    assert_equal(empty1.entities[1].tags.lb_def, "b", "the first empty one holds the next design")
    assert_equal(empty1.label, "Beta", "and is named after it")
    assert_equal(empty2.entities[1].tags.lb_def, "c", "the second one the last")
  end)

  check("a design with no empty blueprint left is counted, and nothing else is touched", function()
    local library = { book("Linked Blueprints", { blueprint("a"), blueprint("b") }) }
    local added, without = blueprint_book.sync(library, definitions, stack_of)
    assert_equal(added, 0)
    assert_equal(without, 1, "Gamma has no place")
  end)

  check("empty blueprints in books inside the book are used too, and books of other names are left alone", function()
    local inner_empty = blueprint()
    local other_empty = blueprint()
    local library = {
      book("Linked Blueprints", { blueprint("a"), book("Group", { inner_empty, blueprint("b") }) }),
      book("My own book", { other_empty }),
    }
    local added = blueprint_book.sync(library, definitions, stack_of)
    assert_equal(added, 1, "Gamma went into the empty blueprint of the group")
    assert_equal(inner_empty.entities[1].tags.lb_def, "c")
    assert_equal(other_empty.entities, nil, "a book of another name is not ours")
  end)

  check("a book that cannot be written is skipped", function()
    local empty = blueprint()
    local locked = book("Linked Blueprints", { empty })
    locked.valid_for_write = false
    local added = blueprint_book.sync({ locked }, definitions, stack_of)
    assert_equal(added, 0)
    assert_equal(empty.entities, nil)
  end)
end
