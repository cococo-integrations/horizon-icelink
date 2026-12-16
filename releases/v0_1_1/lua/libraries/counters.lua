-- What a machine's numbered life counters count, from chapter 10 of the iCE
-- LiNK Web API Specification 1.0.0-R27. Where a name depends on the panel
-- version, the newer one is used. Machines report more counters than the
-- chapter names; those are shown by number.

local M = {}

local FEED = { ["0"] = "Total Feed Counter" }
local FEED_DELIVERY = { ["0"] = "Total Feed Counter", ["1"] = "Total Delivery Counter" }
local CUTS = { ["0"] = "Total Number of Cuts" }
local BOOKS = { ["0"] = "Total Number of Books" }
local TOTAL = { ["0"] = "Total Counter" }

local function stitchliner(second, extra)
  local names = {
    ["0"] = "Total Cutting Counter",
    ["1"] = "Total Counter (Stitch Section)",
    ["2"] = second,
    ["3"] = "Fore-edge Trim Counter",
    ["4"] = "Top and Bottom Front Trim Counter",
    ["5"] = "Top and Bottom Rear Trim Counter",
  }
  for key, name in pairs(extra or {}) do names[key] = name end
  return names
end

-- Keyed by model in lower case without spaces or hyphens.
local MODELS = {
  af402s = FEED, af406t6f = FEED, af406s = FEED, af408f = FEED, af762kll = FEED, af762kls = FEED,
  af566t4f = FEED, afc564akt = FEED, afc566akt = FEED, afc566fkt = FEED,
  afc744a = FEED, afc744s = FEED, afc746a = FEED, afc746s = FEED, afc746f = FEED,
  afv566df = FEED_DELIVERY, afv566f = FEED_DELIVERY, afv566a = FEED_DELIVERY, afv566fkt = FEED_DELIVERY,
  afv564df = FEED_DELIVERY, afv564f = FEED_DELIVERY, afv564a = FEED_DELIVERY, afv564fkt = FEED_DELIVERY,
  apc61ii = CUTS, apc66d = CUTS, apc480 = CUTS, apc610 = CUTS, apc660 = CUTS,
  bq270v = BOOKS, bq280pur = BOOKS, bq470 = BOOKS, bq470v = BOOKS, bq480 = TOTAL, bq500 = TOTAL,
  cra36 = FEED, crf362 = FEED, esf1000 = TOTAL, hcb2 = BOOKS,
  ht30c = { ["0"] = "Total Number of Finished Books", ["1"] = "Total Number of Cuts", ["2"] = "Knife Counter" },
  ht80 = CUTS, ht110 = CUTS,
  ht300 = { ["0"] = "Total Number of Trimmed Books", ["1"] = "Total Number of Cycles", ["2"] = "Total Number of Trim Cycles" },
  ht1000v = { ["0"] = "Total Number of Trimmed Books", ["1"] = "Total Trim Counter (Cycles)" },
  mg600 = { ["0"] = "Total Number of Trim" },
  -- Listed as RD-4055/4055N; the machine also goes by RD-N4055.
  rd4055 = FEED, rdn4055 = FEED,
  sb09s = BOOKS, sb09v = { ["0"] = "Total Number of Books", ["1"] = "Book Counter Leveling Cutter" }, sb17 = BOOKS,
  stitchlinermarkiii = stitchliner("Total Counter (Accumulator Section)"),
  stitchlinermarkiv = stitchliner("Total Counter (ACF)"),
  stitchlinermarkv = stitchliner("Total Counter (ACF)",
    { ["6"] = "CF1 Total Counter", ["7"] = "CF2 Total Counter", ["8"] = "CF3 Total Counter" }),
  stitchliner5500 = TOTAL, stitchliner6000 = TOTAL,
  smsl100 = FEED, spf200a = TOTAL, spf200l = TOTAL, vp66a = FEED,
}
MODELS.smst = {
  ["0"] = "Total Feed Counter",
  ["1"] = "Total Number of Sheets Passed at Entrance",
  ["2"] = "Total Number of Sheets Delivered to the Merge Stacker",
  ["3"] = "Total Number of Sheets Delivered to the B2 Stacker",
}
-- Listed as SMST; its product name is SmartStacker.
MODELS.smartstacker = MODELS.smst

-- Device names are free text ("BQ-500 SBS"), so this takes the longest model
-- found anywhere in the name.
local function names_for(device_name)
  if type(device_name) ~= "string" then return nil end
  local name = string.gsub(string.lower(device_name), "[%s%-]", "")
  local best, found = 0, nil
  for model, names in pairs(MODELS) do
    if #model > best and string.find(name, model, 1, true) then best, found = #model, names end
  end
  return found
end

function M.label(device_name, key)
  local names = names_for(device_name)
  return names and names[key] or "Counter " .. tostring(key)
end

return M
