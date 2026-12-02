"""Tests for Buyer.lua (picking and planning a writ purchase), in Lua 5.1.

    pip install lupa
    python tests/test_buyer.py
"""
import sys
from pathlib import Path

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parent.parent / "CraftmansHelper"

lua = LuaRuntime(unpack_returned_tuples=True)
lua.execute(r"""
ns = {}
ns.Writs = {
    [100] = { quest = 1, tier = "JOURNEYMAN", item = 1, count = 1 },
    [200] = { quest = 2, tier = "ARTISAN", item = 2, count = 3 },
}
CH = { db = { global = {}, profile = {} } }
function CH:NewModule(name) local m = {}; self[name] = m; return m end
ns.CH = CH
-- An Artisan crafted crate (20 x 2 = 40 Favor, 2000 silver back) with two fills.
ns.Crates = { [900] = { name = "Crate", level = 4, crafted = true, bundles = { { 31, 10, "A" }, { 32, 4, "B" } } } }
function _load(src, name) local f = assert(loadstring(src, name)); f('CraftmansHelper', ns) end
""")
g = lua.globals()
for f in ("Prices.lua", "Crates.lua", "AHScan.lua", "Buyer.lua"):
    g._load((ADDON / f).read_text(encoding="utf-8"), f)
B = g.CH.Buyer

failures = 0


def check(name, cond, detail=""):
    global failures
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail}"))
    failures += 0 if cond else 1


lua.execute(r"""
-- 100: writ sold as auctions, item 1 a commodity. 200: writ a commodity, item 2 sold as auctions.
listed = {
    [100] = { { p = 500, w = true, l = {} }, { { price = 500, count = 1, id = 11 }, { price = 900, count = 1, id = 12 } } },
    [1]   = { { p = 100, l = { { 100, 1 }, { 300, 5 } } } },
    [200] = { { p = 2000, l = { { 2000, 4 } } } },
    [2]   = { { p = 700, w = true, l = {} }, { { price = 700, count = 1, id = 21 }, { price = 800, count = 1, id = 22 } } },
}
function get(id) local x = listed[id]; if x then return x[1], x[2] end end
bags = {}
function have(id) return bags[id] or 0 end
""")

p = B.Plan(100, g.get, g.have)
check("writ + item: two steps", p is not None and len(p.steps) == 2 and p.cost == 600, p and p.cost)
check("auction step keeps the cheapest auction ID", p.steps[1].auctions[1].id == 11 and p.steps[1].cost == 500)
check("commodity step: unit price for the quote", p.steps[2].unit == 100 and p.steps[2].n == 1)
check("rep per gold from the fresh cost", abs(p.repPerGold - 75 / 0.06) < 1e-6, p.repPerGold)

p = B.Plan(200, g.get, g.have)
check("needs 3 items, only 2 auctions: no plan", p is None)
lua.execute("bags[2] = 1")
p = B.Plan(200, g.get, g.have)
check("items you carry aren't bought again", p is not None and p.steps[2].n == 2 and p.cost == 2000 + 1500,
      p and p.cost)
lua.execute("bags[100] = 1")
p = B.Plan(100, g.get, g.have)
check("writ in bags: only the item", len(p.steps) == 1 and p.steps[1].itemID == 1 and p.cost == 100)
lua.execute("bags[1] = 1")
check("writ and item in bags: nothing to buy", len(B.Plan(100, g.get, g.have).steps) == 0)
lua.execute("bags = {}; listed[1] = nil")
check("item not listed: no plan", B.Plan(100, g.get, g.have) is None)

# Planned prices (the price source's, before the search), as Naowh Forever's buyer compares with its last scan.
lua.execute("listed[1] = { { p = 100, l = { { 100, 1 }, { 300, 5 } } } }; bags = {}")
p = B.Compare(B.Plan(100, g.get, g.have), lua.eval("{ [100] = 480, [1] = 100 }"))
check("planned cost and rep per gold", p.plannedCost == 580 and abs(p.plannedRepPerGold - 75 / 0.058) < 1e-6,
      (p.plannedCost, p.plannedRepPerGold))
check("within 10%: no warning", p.above is None and p.steps[1].above is None)
p = B.Compare(B.Plan(100, g.get, g.have), lua.eval("{ [100] = 300, [1] = 100 }"))
check("writ 67% over its planned price", p.steps[1].above == 67 and p.steps[2].above is None, p.steps[1].above)
check("whole plan over by 50%", p.above == 50, p.above)
p = B.Compare(B.Plan(100, g.get, g.have), lua.eval("{ [100] = 300 }"))
check("an item without a planned price: no plan total", p.plannedCost is None and p.above is None
      and p.steps[1].above == 67)
check("exactly 10% over: no warning", B.Above(110, 100) is None and B.Above(111, 100) == 11)
check("no planned price: no warning", B.Above(500, None) is None and B.Above(500, 0) is None)

# Auctions without an ID (your own, or your other characters') are skipped.
lua.execute("""listed[100] = { { p = 300, w = true, l = {} }, { { price = 300, count = 1 }, { price = 500, count = 1, id = 11 } } }
listed[1] = { { p = 100, l = { { 100, 1 } } } }; bags = {}""")
p = B.Plan(100, g.get, g.have)
check("own auction skipped: the next one is bought", p.steps[1].auctions[1].id == 11 and p.steps[1].cost == 500,
      p.steps[1].cost)

# Crates: the empty crate and the cheapest fill on the fresh prices.
lua.execute("""listed[900] = { { p = 5000, w = true, l = {} }, { { price = 5000, count = 1, id = 90 } } }
listed[31] = { { p = 100, l = { { 100, 10 } } } }
listed[32] = { { p = 200, l = { { 200, 4 } } } }
bags = {}; ns.CH.db.profile.pouchInRepPerGold = false""")
c = B.PlanCrate(900, g.get, g.have)
check("crate: the cheaper fill (4 x 200 over 10 x 100)", c.bundle == 32 and c.cost == 5800 and len(c.steps) == 2,
      (c.bundle, c.cost))
check("crate: copper per Favor", c.favor == 40 and c.ratio == 5800 / 40, (c.favor, c.ratio))
lua.execute("bags[31] = 9")
c = B.PlanCrate(900, g.get, g.have)
check("crate: a fill you mostly carry wins", c.bundle == 31 and c.steps[2].n == 1 and c.cost == 5100, (c.bundle, c.cost))
lua.execute("bags = { [900] = 1 }; listed[32] = nil")
c = B.PlanCrate(900, g.get, g.have)
check("crate in bags, unlisted fill skipped: only the other fill", len(c.steps) == 1 and c.bundle == 31 and c.cost == 1000)
lua.execute("ns.CH.db.profile.pouchInRepPerGold = true")
check("crate: silver back when money back counts", B.Ratio(c, 3000) == (3000 - 2000) / 40)
lua.execute("ns.CH.db.profile.pouchInRepPerGold = false; listed[31] = nil")
check("crate: no fill listed: no plan", B.PlanCrate(900, g.get, g.have) is None)
c = B.Compare(B.PlanCrate(900, lua.eval("function(id) if id == 900 then return { p = 5000, w = true, l = {} }, { { price = 5000, count = 1, id = 90 } } elseif id == 32 then return { p = 300, l = { { 300, 4 } } } end end"), lua.eval("function() return 0 end")),
              lua.eval("{ [900] = 5000, [32] = 200 }"))
check("crate: planned per Favor; the fill 50% over, the whole 7% (no warning)", c.plannedCost == 5800 and c.plannedRatio == 5800 / 40 and c.above is None
      and c.steps[2].above == 50, (c.plannedCost, c.above, c.steps[2].above))

print("All passed" if failures == 0 else f"{failures} failure(s)")
sys.exit(1 if failures else 0)
