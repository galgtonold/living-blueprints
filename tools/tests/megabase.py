"""The mod on a megabase: how much of each tick it costs with hundreds of placements.

The save is Klonan's "4k trains Megagrid" (10k SPM, base game and Elevated Rails, 3.5 million entities), from factoriobench.com, kept in
.itest/megabase (download it with --download: 127 MB). `setup` loads it with the mod, finds the rows of machines that repeat (by recipe, rows of
the same layout), makes a design of the first of each of the larger groups and tracks every row of the group as its placement (26 designs, 715
placements), and saves that as .itest/data-m/saves/lb-megabase-715-placements.zip. `profile` runs that save with the mod's timing on and lists the
handlers by their worst tick; `bench` runs the game's own benchmark (ms a tick) on the save without the mod, with the mod and no designs, and with
the placements.

Usage: python tools/tests/megabase.py download | setup | profile [TICKS] | bench [TICKS]
       (instance m, no client; the mods folders are described in tools/TESTING.md, "Performance on a megabase")
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import collections
import json
import os
import re
import subprocess
import sys
import urllib.request

os.environ["LB_INSTANCE"] = "m"
os.environ["LB_HEADLESS"] = "1"

import integration_test as t  # noqa: E402

URL = "https://assets.factoriobench.com/maps/677f092e4d3d191cadba75b93e56c695e7070fbf2b90457ce0db68febbf82ba7.zip"
ORIGINAL = t.ITEST / "megabase" / "klonan-4k-trains-megagrid.zip"
PLACED = t.ITEST / "data-m" / "saves" / "lb-megabase-715-placements.zip"
RECIPES = ["advanced-circuit", "electronic-circuit", "plastic-bar", "copper-cable", "iron-gear-wheel", "low-density-structure", "processing-unit"]

# The rows of machines of one recipe (machines within `gap` tiles of each other), the area of each (grown by `margin`), grouped by what stands in
# them, relative to the area: the four largest groups.
MATCH = r'''
local recipe, gap, margin = %s, %d, %f
local s = game.surfaces.nauvis
local ms = {}
for _, e in pairs(s.find_entities_filtered{type = {'assembling-machine', 'furnace'}}) do
  local r = e.get_recipe() if r and r.name == recipe then ms[#ms + 1] = e end
end
local seen, clusters = {}, {}
for i in ipairs(ms) do
  if not seen[i] then
    local stack, members = { i }, {}
    seen[i] = true
    while #stack > 0 do
      local k = table.remove(stack) members[#members + 1] = ms[k]
      for j, o in ipairs(ms) do
        if not seen[j] and math.abs(o.position.x - ms[k].position.x) <= gap and math.abs(o.position.y - ms[k].position.y) <= gap then
          seen[j] = true stack[#stack + 1] = j end
      end
    end
    local l, t, r, b = math.huge, math.huge, -math.huge, -math.huge
    for _, m in ipairs(members) do l = math.min(l, m.position.x) t = math.min(t, m.position.y) r = math.max(r, m.position.x) b = math.max(b, m.position.y) end
    clusters[#clusters + 1] = { x = math.floor(l - margin), y = math.floor(t - margin), w = math.ceil(r - l + 2 * margin), h = math.ceil(b - t + 2 * margin) }
  end
end
local function signature(c)
  local parts = {}
  for _, e in pairs(s.find_entities_filtered{area = {{c.x, c.y}, {c.x + c.w, c.y + c.h}}}) do
    if e.type ~= 'character' and e.type ~= 'resource' and e.type ~= 'tree' and e.type ~= 'simple-entity' and e.type ~= 'fish'
        and e.position.x > c.x and e.position.x < c.x + c.w and e.position.y > c.y and e.position.y < c.y + c.h then
      local r = (e.type == 'assembling-machine' or e.type == 'furnace') and e.get_recipe()
      parts[#parts + 1] = e.name .. '@' .. (e.position.x - c.x) .. ',' .. (e.position.y - c.y) .. ':' .. e.direction .. ':' .. (r and r.name or '')
    end
  end
  table.sort(parts)
  return table.concat(parts, ';'), #parts
end
local groups = {}
for _, c in ipairs(clusters) do
  local sig, n = signature(c)
  groups[sig] = groups[sig] or { parts = n, members = {} }
  table.insert(groups[sig].members, { x = c.x, y = c.y, w = c.w, h = c.h })
end
local list = {}
for _, g in pairs(groups) do list[#list + 1] = g end
table.sort(list, function(a, b) return #a.members > #b.members end)
local top = {}
for i = 1, math.min(4, #list) do top[i] = list[i] end
rcon.print(helpers.table_to_json({ clusters = #clusters, groups = #list, top = top }))
'''


def server(mods, save):
    t.MODS = t.ITEST / mods
    (t.ITEST / "data-m" / "saves").mkdir(parents=True, exist_ok=True)
    game = t.Game(t.start_server(from_save=save))
    game.rcon.sock.settimeout(600)
    return game


def setup():
    game = server("mods-mega", ORIGINAL)
    try:
        for recipe in RECIPES:
            found = json.loads(game.run(MATCH % ('"%s"' % recipe, 8, 3.5)))
            for index, group in enumerate(found["top"]):
                if len(group["members"]) < 4:
                    continue
                first = group["members"][0]
                name = f"{recipe.replace('-', ' ').capitalize()} row {index + 1}"
                design = game.call("create_design", name, first["x"], first["y"], first["x"] + first["w"], first["y"] + first["h"])
                for member in group["members"]:
                    game.call("track", design["id"], member["x"], member["y"], 0)
                print(name, len(group["members"]), "placements", flush=True)
        game.wait_ticks(600)
        placed = game.call("instances")
        print(len(placed), "placements,", sum(1 for i in placed if i.get("conflicts")), "with conflicts")
        game.run(f'game.server_save("{PLACED.stem}")')
        t.wait_until(lambda: PLACED.exists() and PLACED.stat().st_size > 1e8, 600, 2)
        game.wait_ticks(300)
        print("saved", PLACED)
    finally:
        game.rcon.close()
        t.stop_server()


def profile(ticks):
    log = t.ITEST / "data-m" / "factorio-current.log"
    game = server("mods-mega", PLACED)
    try:
        mark = log.stat().st_size
        game.call("perf_enable", True)
        game.run("game.speed = 10")
        game.wait_ticks(ticks)
        game.call("perf_enable", False)
    finally:
        game.rcon.close()
        t.stop_server()
    rows = collections.defaultdict(list)
    with open(log, "r", errors="ignore") as handle:
        handle.seek(mark)
        for line in handle:
            match = re.search(r"living-blueprints: perf (.+?) Duration: ([0-9.]+)ms", line)
            if match:
                rows[match.group(1)].append(float(match.group(2)))
    print(f"{'handler':50s} {'total ms':>10s} {'max ms':>9s} {'n':>6s}   ({ticks} ticks)")
    for name, values in sorted(rows.items(), key=lambda kv: -max(kv[1]))[:20]:
        print(f"{name[:50]:50s} {sum(values):10.1f} {max(values):9.1f} {len(values):6d}")


def bench(ticks):
    t.instance_config("config", "data")
    for title, save, mods in (("without the mod", ORIGINAL, "mods-mega-bare"), ("with the mod, no designs", ORIGINAL, "mods-mega-play"),
                              ("with the mod, 715 placements", PLACED, "mods-mega-play")):
        out = subprocess.run([str(t.FACTORIO), "--config", str(t.CONFIG), "--benchmark", str(save), "--benchmark-ticks", str(ticks),
                              "--benchmark-runs", "2", "--disable-audio", "--mod-directory", str(t.ITEST / mods)], capture_output=True, text=True).stdout
        averages = re.findall(r"avg: ([0-9.]+) ms, min: [0-9.]+ ms, max: ([0-9.]+) ms", out)
        print(f"{title:32s}", ", ".join(f"avg {a} ms (max {m})" for a, m in averages))


def main() -> int:
    command = sys.argv[1] if len(sys.argv) > 1 else "bench"
    ticks = int(sys.argv[2]) if len(sys.argv) > 2 else 3600
    if command == "download":
        ORIGINAL.parent.mkdir(parents=True, exist_ok=True)
        urllib.request.urlretrieve(URL, ORIGINAL)
        print("downloaded", ORIGINAL)
    elif command == "setup":
        setup()
    elif command == "profile":
        profile(ticks)
    else:
        bench(ticks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
