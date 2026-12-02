"""Tests for the lists in the Auction House's Craftman's tab (UI/AuctionTab.lua), in Lua 5.1.

    pip install lupa
    python tests/test_auctiontab.py
"""
import sys
from pathlib import Path

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parent.parent / "CraftmansHelper"

lua = LuaRuntime(unpack_returned_tuples=True)
lua.execute(r"""
ns = { STATUS = { DONE = "done", ACTIVE = "active", INBAGS = "inbags" } }
ns.Writs = {
    [1] = { name = "Robe", item = 11, count = 1, tier = "JOURNEYMAN", profs = { "TAILORING" } },
    [2] = { name = "Bolt", item = 12, count = 4, tier = "EXPERT", profs = { "TAILORING" } },
    [3] = { name = "Bomb", item = 13, count = 2, tier = "JOURNEYMAN", profs = { "ENGINEERING" } },
    [4] = { name = "Shared", item = 14, count = 1, tier = "ARTISAN", profs = { "BLACKSMITHING", "ENGINEERING" } },
}
function LibStub() return {} end
local Module = {}
function Module:RegisterEvent() end
CH = { db = { profile = {} } }
function CH:NewModule(name) return setmetatable({}, { __index = Module }) end
ns.CH = CH
function tContains(t, v) for _, x in ipairs(t) do if x == v then return true end end return false end
states = {}
CH.Tracker = { GetState = function(_, id) return states[id] or { status = "available" } end }
CH.UI = { Kit = { MatchesKeys = function() return true end } }
keyOf = {}
for id in pairs(ns.Writs) do keyOf[id] = { zone = "Zone", cont = 1, npc = "npc" } end
function _load(src, name) local f = assert(loadstring(src, name)); f('CraftmansHelper', ns) end
function ids(out)
    local t = {}
    for _, e in ipairs(out) do table.insert(t, e.id) end
    table.sort(t)
    local s = {}
    for _, v in ipairs(t) do table.insert(s, tostring(v)) end
    return table.concat(s, ",")
end
""")
g = lua.globals()
g._load((ADDON / "UI" / "AuctionTab.lua").read_text(encoding="utf-8"), "AuctionTab.lua")
Entries = g.CH.AuctionTab._Entries

failures = 0


def check(name, cond, detail=""):
    global failures
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail}"))
    failures += 0 if cond else 1


def entries(list_, **ah):
    settings = {"zone": "ALL", "npc": "ALL", "level": "ALL", "profession": "ALL", "hideDone": False,
                "hideOwned": False}
    settings.update(ah)
    return g.ids(Entries(list_, lua.table_from(settings), g.keyOf))


check("writs: all", entries("writs") == "1,2,3,4", entries("writs"))
check("writs: one profession", entries("writs", profession="TAILORING") == "1,2", entries("writs", profession="TAILORING"))
check("writs: a writ two professions make passes for each",
      entries("writs", profession="ENGINEERING") == "3,4" and entries("writs", profession="BLACKSMITHING") == "4")
check("writs: profession and level together", entries("writs", profession="TAILORING", level="EXPERT") == "2")
check("writs: older settings without a profession", entries("writs", profession=None) == "1,2,3,4")
check("writ items: one profession", entries("items", profession="ENGINEERING") == "13,14",
      entries("items", profession="ENGINEERING"))
lua.execute('states[1] = { status = "done" }')
check("writs: hide done today with a profession", entries("writs", profession="TAILORING", hideDone=True) == "2")

# Clicking a writ searches the Buy screen for the item's name: it finds the writ and the item.
lua.execute("""
names = { [11] = "Robe of Silk" }
C_Item = { GetItemNameByID = function(id) return names[id] end }
searched, barShown, buyClicked = nil, true, false
AuctionHouseFrame = {
    IsShown = function() return true end,
    BuyTab = { Click = function() buyClicked = true; barShown = true end },
    SearchBar = { SetSearchText = function(_, t) searched = t end, StartSearch = function() end,
                  IsVisible = function() return barShown end },
}""")
Tab = g.CH.AuctionTab
check("writ search text: the item's name", Tab.WritSearchText(1) == "Robe of Silk")
check("writ search text: the data's name when the game doesn't know it yet", Tab.WritSearchText(2) == "Bolt")
check("writ search: searches without quotes", Tab.SearchWrit(Tab, 1) is True and g.searched == "Robe of Silk")
lua.execute("searched = nil; barShown = false")
check("writ search: another tab showing (Auctionator): left to the link", Tab.SearchWrit(Tab, 1) is False
      and g.searched is None)
check("writ search from our tab: switches to the Buy screen", Tab.SearchWrit(Tab, 2, True) is True
      and g.buyClicked is True and g.searched == "Bolt")
lua.execute("AuctionHouseFrame.IsShown = function() return false end; searched = nil")
check("writ search: Auction House closed", Tab.SearchWrit(Tab, 1, True) is False and g.searched is None)
check("Buy screen not shown while the Auction House is closed", Tab.BuyScreenShown(Tab) is False)
lua.execute("AuctionHouseFrame.IsShown = function() return true end; barShown = true")
check("Buy screen shown", Tab.BuyScreenShown(Tab) is True)
lua.execute("barShown = false")
check("Buy screen hidden behind another tab", Tab.BuyScreenShown(Tab) is False)

# Ctrl-click: a writ's item, a crate's cheapest priced fill (else its first), nothing for other lists.
lua.execute("""
CH.AHScan = { Get = function() return nil end }
prices = { [51] = 900, [52] = 400 }
ns.Prices = { GetItemPrice = function(id) return prices[id] end }
crate = { id = 500, extra = { { { 50, 10, "Unpriced" }, { 51, 2, "Dear" }, { 52, 3, "Cheap" } } } }""")
check("ctrl-click a writ: its item", Tab.CtrlClickItem("writs", lua.eval("{ id = 3 }")) == 13)
check("ctrl-click a crate: the cheapest priced fill (3 x 400 over 2 x 900)", Tab.CtrlClickItem("crates", g.crate) == 52,
      Tab.CtrlClickItem("crates", g.crate))
lua.execute("prices = {}")
check("ctrl-click a crate without prices: its first fill", Tab.CtrlClickItem("crates", g.crate) == 50)
check("ctrl-click a writ item: its (first) writ", Tab.CtrlClickItem("items", lua.eval("{ id = 13, writs = { 3, 4 } }")) == 3)
check("ctrl-click a material: its crate", Tab.CtrlClickItem("mymaterials", lua.eval("{ id = 52, crate = 500 }")) == 500)

# One click rule for every list: click both / the row, shift the row, ctrl the counterpart.
lua.execute("""
keys = {}
function IsAltKeyDown() return keys.alt == true end
function IsControlKeyDown() return keys.ctrl == true end
function IsModifiedClick(what) return what == "CHATLINK" and keys.shift == true end
shown, linked = {}, {}
function CH.AuctionTab:ShowInBuyScreen(id) table.insert(shown, id) end
C_Item.GetItemInfo = function(id) return "item" .. id, "link" .. id end
CH.UI.Kit.InsertLink = function(link) table.insert(linked, link) end
AuctionHouseFrame.IsShown = function() return true end
barShown = false
function click(r, k) keys = k or {}; shown, linked, searched = {}, {}, nil; return CH.AuctionTab:RowClick(r) end""")


def click(r, **k):
    handled = g.click(lua.table_from(r), lua.table_from(k))
    return handled, list(g.shown.values()), list(g.linked.values()), g.searched


writ = Tab.RowFor("writs", lua.eval("{ id = 1 }"))
check("row: writ", writ.kind == "writ" and writ.writ == 1 and writ.other == 11 and writ.inTab is True)
item = Tab.RowFor("items", lua.eval("{ id = 13, writs = { 3 } }"))
check("row: writ item", item.kind == "item" and item.writ == 3 and item.other == 3)
mat = Tab.RowFor("materials", lua.eval("{ id = 52, crate = 500 }"))
check("row: material", mat.kind == "material" and mat.writ is None and mat.other == 500)
check("click a writ: both in one search", g.click(writ) and g.searched == "Robe of Silk" and len(g.shown) == 0)
check("click an item: both in one search", g.click(item) and g.searched == "Bomb")
check("click a material: just it", g.click(mat) and list(g.shown.values()) == [52] and g.searched is None)
check("shift-click: just the row", click({"id": 1, "other": 11, "writ": 1, "kind": "writ", "inTab": True}, shift=True)[1] == [1])
check("ctrl-click: the counterpart", click({"id": 1, "other": 11, "writ": 1, "kind": "writ", "inTab": True}, ctrl=True)[1] == [11])
check("alt-click a row without a writ or crate: left to the caller", click({"id": 52, "kind": "material", "inTab": True}, alt=True)[0] is False)
lua.execute("""bought, crates = {}, {}
CH.Buyer = { Start = function(_, id) table.insert(bought, id) end, StartCrate = function(_, id) table.insert(crates, id) end }""")
check("alt-click a crate: buys it and a fill", click({"id": 500, "other": 52, "kind": "crate"}, alt=True)[0] is True
      and list(g.crates.values()) == [500])
check("alt-click a material: buys its crate and a fill", click({"id": 52, "other": 500, "kind": "material"}, alt=True)[0] is True
      and list(g.crates.values()) == [500, 500])
check("alt-click a writ: buys it", click({"id": 1, "other": 11, "writ": 1, "kind": "writ"}, alt=True)[0] is True
      and list(g.bought.values()) == [1])
check("alt-click a writ item: buys its writ", click({"id": 13, "other": 3, "writ": 3, "kind": "item"}, alt=True)[0] is True
      and list(g.bought.values()) == [1, 3])
check("alt-click in All Writs: left for its waypoints",
      click({"id": 1, "writ": 1, "kind": "writ", "noPlain": True}, alt=True)[0] is False and len(g.bought) == 2)

# The main window's lists: the Buy screen when it shows, else a link (chat, or Auctionator's search).
main = {"id": 1, "other": 11, "writ": 1, "kind": "writ"}
lua.execute("barShown = false")  # the plain clicks above switched to the Buy screen
check("main, Auctionator showing: shift links", click(main, shift=True)[2] == ["link1"])
lua.execute("barShown = true")
check("main, Buy screen showing: shift shows it", click(main, shift=True)[1] == [1])
lua.execute("CH.AuctionTab.holder = { IsVisible = function() return true end }; barShown = false")
check("main, our tab showing: ctrl shows it", click(main, ctrl=True)[1] == [11])
lua.execute("CH.AuctionTab.holder = nil")
check("main, no waypoint list: plain click searches", click(main)[3] == "Robe of Silk")
check("All Writs: a plain click is left for the waypoint", click(dict(main, noPlain=True))[0] is False)
lua.execute("AuctionHouseFrame.IsShown = function() return false end")
check("Auction House closed: plain click left to the caller", click(main)[0] is False)
check("Auction House closed: ctrl links the counterpart", click(main, ctrl=True)[2] == ["link11"])
check("Auction House closed: alt-click left to the caller", click(main, alt=True)[0] is False and len(g.bought) == 2)
check("no counterpart: ctrl-click left to the caller", click({"id": 1, "kind": "crate"}, ctrl=True)[0] is False)

# The hints say the same.
lua.execute("""lines = {}
tip = { AddLine = function(_, t) table.insert(lines, t) end }
function hints(r) lines = {}; CH.AuctionTab:AddClickHints(r, tip); return table.concat(lines, " | ") end""")
h = g.hints(lua.table_from(main))
check("hints, closed: links", h == "Shift-click to link the writ, ctrl-click to link the item it asks for.", h)
lua.execute("AuctionHouseFrame.IsShown = function() return true end")
h = g.hints(lua.table_from(main))
check("hints, open: the three clicks", h == "Click to search the Auction House for the writ and its item. | "
      "Shift-click for just the writ, ctrl-click for just the item. | Alt-click to buy the writ and its item, again for each next step.", h)
h = g.hints(lua.table_from(dict(main, noPlain=True)))
check("hints, All Writs: no plain click", h == "Shift-click for just the writ, ctrl-click for just the item.", h)
h = g.hints(lua.table_from({"id": 500, "other": 52, "kind": "crate"}))
check("hints, crate", h == "Click to open it in the Auction House. | Shift-click for the crate, ctrl-click for its "
      "cheapest fill. | Alt-click to buy the crate and its cheapest fill, again for each next step.", h)

print()
print("All passed" if failures == 0 else f"{failures} test(s) failed")
sys.exit(1 if failures else 0)
