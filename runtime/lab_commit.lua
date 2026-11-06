local shared = require("runtime.lab_shared")
local library, world, sync, model, expand, lab = shared.library, shared.world, shared.sync, shared.model, shared.expand, shared.lab
local MARGIN, state_root, surface, inside_outline, beyond_outline = shared.MARGIN, shared.state_root, shared.surface, shared.inside_outline, shared.beyond_outline
local clear_area, live_links, close_session, return_player, capture_parts, tiles_in = shared.clear_area, shared.live_links, shared.close_session, shared.return_player, shared.capture_parts, shared.tiles_in
local test_parts_in, next_element_id, reuse_finder = shared.test_parts_in, shared.next_element_id, shared.reuse_finder
local size_at = shared.size_at
local perf = require("runtime.perf")

-- How many pairs of parts overlap in a design with everything it contains.
local function overlap_count(definitions, definition_id)
  local ok, elements = pcall(expand.local_elements, definitions, definition_id)
  if not ok then
    return 0
  end
  local list = {}
  for _, element_state in pairs(elements) do
    list[#list + 1] = element_state
  end
  if #list > 1500 then
    return 0
  end
  local count = 0
  for i = 1, #list do
    for j = i + 1, #list do
      if world.overlaps(list[i], list[j]) then
        count = count + 1
      end
    end
  end
  return count
end

-- Commits the player's open lab definition and syncs its dependents.
function lab.commit(player, force_overlaps)
  local root = state_root()
  local open = root.open[player.index]
  if not open then
    return nil, { "lb.reason-none-open" }
  end
  if lab.container_open(open.definition) then
    return nil, { "lb.reason-container-open" }
  end
  local stage = perf.stages("committing")
  lab.prune_links(player)
  local definition = library.read(open.definition)
  if not definition then
    -- The design no longer exists; end the session rather than fail.
    return_player(player, open)
    close_session(root, player.index)
    return nil, { "lb.reason-gone" }
  end
  local lab_surface = surface()
  -- A band around the slot, the same as the one that is cleared: parts placed just outside
  -- the slot are kept rather than lost.
  local area = {
    left_top = { x = open.origin.x - MARGIN, y = open.origin.y - MARGIN },
    right_bottom = { x = open.origin.x + size_at(open.origin) + MARGIN, y = open.origin.y + size_at(open.origin) + MARGIN },
  }
  -- Links added in this session take effect now, so their parts are recognised below.
  -- A link to a design deleted meanwhile is dropped rather than failing the save.
  for _, link in ipairs(live_links(open.links)) do
    local link_id = link.definition
    local n = 1
    while definition.children[link_id] do
      n = n + 1
      link_id = link.definition .. "_" .. n
    end
    definition.children[link_id] = {
      definition = link.definition,
      position = { x = link.position.x, y = link.position.y },
      rotation = link.rotation,
      loop = link.loop,
      params = next(link.params or {}) ~= nil and link.params or nil,
      when = link.when and #link.when > 0 and link.when or nil,
      design_param = link.design_param,
    }
  end

  -- Links taken out in this session are gone before anything is compared, so buildings that stood for them
  -- are the design's own (a detached child) rather than ignored.
  for link_id in pairs(open.removed or {}) do
    definition.children[link_id] = nil
  end

  -- Child elements are shown in the lab but belong to their own definitions; edits to
  -- them are not taken into this definition.
  local candidate_definitions = library.read_all()
  candidate_definitions[definition.id] = definition
  local child_states = {}
  local expanded_ok, expanded = pcall(expand.local_elements, candidate_definitions, definition.id, nil, true)
  if not expanded_ok then
    return { problems = { tostring(expanded) } }
  end
  for element_id, element_state in pairs(expanded) do
    if string.find(element_id, "/", 1, true) then
      child_states[#child_states + 1] = element_state
    end
  end

  stage("preparing")
  local elements = {}
  local ignored_child_entities = 0
  local parts, kept_ids = capture_parts(lab_surface, player.force, area), {}
  local reuse_id = reuse_finder(definition.elements)
  stage("capturing the parts")
  for _, entry in ipairs(parts) do
    local local_state = entry.state
    local_state.position = { x = local_state.position.x - open.origin.x, y = local_state.position.y - open.origin.y }
    -- A part that came from another design carries that design's tag, so it is told apart by
    -- the tag. Matching by name and position alone would take a child's ghost for this
    -- design's own identical part, or drop the part when the child is not linked yet.
    -- A child's part carries the child's element id ("child/part"), whatever design it is in.
    local tag_element = entry.tags and entry.tags.lb_el
    local tag_definition = entry.tags and entry.tags.lb_def
    local from_child = (tag_element ~= nil and string.find(tag_element, "/", 1, true) ~= nil)
      or (tag_definition ~= nil and tag_definition ~= definition.id)
      or lab.is_child_part(open, entry.world)
    if not from_child and tag_definition == nil then
      for _, child_state in ipairs(child_states) do
        if child_state.name == local_state.name and math.abs(child_state.position.x - local_state.position.x) < 0.01
          and math.abs(child_state.position.y - local_state.position.y) < 0.01 then
          from_child = true
          break
        end
      end
    end
    if not inside_outline(local_state.position, size_at(open.origin)) then
      -- Captured because it overlaps the area, but outside the outline: not part of the design,
      -- and not saved. The warning above already says so.
    elseif from_child then
      ignored_child_entities = ignored_child_entities + 1
    else
      local element_id = reuse_id(local_state) or next_element_id()
      elements[element_id] = local_state
      kept_ids[entry] = element_id
    end
  end
  stage("matching the parts")
  definition.wires = world.wires_between(parts, function(entry)
    return kept_ids[entry]
  end)
  stage("wires")
  -- A linked child's parts must lie inside the outline too, or the design could not be opened again.
  for _, child_state in ipairs(child_states) do
    if not inside_outline(child_state.position, size_at(open.origin)) then
      return nil, { "lb.reason-child-outside" }
    end
  end
  definition.elements = elements
  -- The parameters, which parts use them, and what the child designs get from them.
  lab.apply_renames_to(open)
  local edited_params = open.meta and open.meta.params or definition.params or {}
  local bindings, released = lab.collect_bindings(open, parts, kept_ids, edited_params)
  definition.bindings = next(bindings) ~= nil and bindings or nil
  definition.params = #edited_params > 0 and edited_params or nil
  definition.param_counter = open.meta and open.meta.param_counter or definition.param_counter
  stage("bindings")
  definition.ask_params = open.meta and open.meta.ask_params
  lab.apply_link_edits(open, definition)
  definition.version = definition.version + 1
  -- The metadata edited in the panel is saved with the parts.
  if open.meta then
    if open.meta.name and open.meta.name ~= "" then
      definition.name = open.meta.name
    end
    definition.description = open.meta.description or ""
    definition.group = open.meta.group ~= "" and open.meta.group or nil
    definition.icons = open.meta.icons or {}
    definition.snap = open.meta.snap
  end
  -- The test parts are kept with the design, apart from its parts.
  definition.tests = test_parts_in(lab_surface, open.origin)
  definition.tiles = tiles_in(lab_surface, area, open.origin)
  definition.trains = world.capture_trains(lab_surface, player.force, area, open.origin)

  stage("tests, tiles, trains")
  -- Validate before anything is written: an invalid design is refused, and the lab stays
  -- open so the player can fix it.
  local candidate = library.read_all()
  candidate[definition.id] = definition
  local problems = model.validate(candidate, definition.id)
  if #problems > 0 then
    return { problems = problems }
  end

  stage("validating")
  -- A change must not make parts of the designs that contain this one lie on top of each other unnoticed: they
  -- would be rebuilt there blindly. The player is told, and may save anyway.
  if not force_overlaps then
    local current = library.read_all()
    local hits = {}
    for container_id in pairs(candidate) do
      if container_id ~= definition.id and sync.depends_on(candidate, container_id, definition.id) then
        local added = overlap_count(candidate, container_id) - overlap_count(current, container_id)
        if added > 0 then
          hits[#hits + 1] = { name = candidate[container_id].name, count = added }
        end
      end
    end
    if #hits > 0 then
      table.sort(hits, function(a, b)
        return a.name < b.name
      end)
      return { overlaps = hits }
    end
  end

  -- A design that contains this one must still open afterwards, so its new layout is checked too.
  for container_id in pairs(candidate) do
    if container_id ~= definition.id and sync.depends_on(candidate, container_id, definition.id)
      and beyond_outline(container_id, candidate) then
      return { problems = { "container would not fit" } }
    end
  end

  stage("checking containers")
  library.write(definition)
  stage("writing the design")
  clear_area(lab_surface, open.origin)
  close_session(root, player.index)
  return_player(player, open)

  stage("closing the session")
  local summary = sync.definition_changed(definition.id)
  stage("syncing the placements")
  summary.ignored_child_entities = ignored_child_entities
  summary.released_bindings = released
  return summary
end

-- A fresh element id (for designs made from outside the editing area, such as an import).
function lab.new_element_id()
  return next_element_id()
end

-- Creates a definition from an area of the world the player chooses.
-- `keep`, when given, is asked about each captured entry and drops those it answers false for.
function lab.capture(surface_ref, force, definition_id, name, area, keep)
  local origin = { x = math.floor(area.left_top.x), y = math.floor(area.left_top.y) }
  local elements = {}
  local captured, ids = world.capture(surface_ref, force, area), {}
  for _, entry in ipairs(captured) do
    if keep and not keep(entry) then
      goto skip
    end
    local local_state = entry.state
    local_state.position = { x = local_state.position.x - origin.x, y = local_state.position.y - origin.y }
    ids[entry] = next_element_id()
    elements[ids[entry]] = local_state
    ::skip::
  end
  library.create(definition_id, name)
  local definition = library.read(definition_id)
  definition.wires = world.wires_between(captured, function(entry)
    return ids[entry]
  end)
  definition.elements = elements
  definition.tiles = tiles_in(surface_ref, area, origin)
  definition.trains = world.capture_trains(surface_ref, force, area, origin)
  library.write(definition)
  return definition
end
