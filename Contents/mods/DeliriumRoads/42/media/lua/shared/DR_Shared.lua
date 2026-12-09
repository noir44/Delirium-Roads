-- Delirium Roads - definitions shared by client and server.
--
-- City Hall staff (Delirium Economy) mend the cracked roads: a timed action
-- on a cracked tile, a mason's trowel and a bag of asphalt mix (15 tiles a
-- bag), made on the mod's own powered benches (DR_Benches.lua: crusher, kiln,
-- ball mill, asphalt kettle). Staff are paid their monthly salary by
-- Economy; this mod pays nothing itself. A mended tile cracks again after
-- about DelRoads.RepairLastsDays game days. A mayor can mark road work
-- orders (a rectangle of the map); with DelRoads.RequireOrder on, staff may
-- mend only inside an open order of their own hall.
--
-- The cracks are the engine's erosion (zombie.erosion.categories.StreetCracks):
-- an attached sprite d_streetcracks_1_* on the floor object, laid by
-- ErosionMain.LoadGridsquare on the client too, every time a square loads.
-- Removing it on the server would not reach the clients, so every client
-- strips it itself from the mended tiles the server lists (DR_Client.lua).

require "DE_Shared"

DelRoads = DelRoads or {}
DelRoads.MODULE = "DelRoads"
DelRoads.ORDERS_KEY = "DelRoads_Orders"
DelRoads.CRACK_PREFIX = "d_streetcracks"
-- Mended tiles are kept and sent in buckets of BUCKET x BUCKET tiles.
DelRoads.BUCKET = 100
-- How far from the tile the player may stand when the server checks.
DelRoads.REACH = 3
-- Largest side of a work order, in tiles.
DelRoads.ORDER_MAX_SIDE = 1000

-- The organization activity (Delirium Economy) the admin ticks for a road
-- service: only its head and staff mend roads and take work orders.
DelRoads.ACTIVITY = "roads"
if DelEcon.addActivity then DelEcon.addActivity(DelRoads.ACTIVITY, "IGUI_DelRoads_Activity") end
-- A separate tick for the customer side: only the head of an organization
-- with it marks out work orders (user decision 2026-11-17).
DelRoads.ORDER_ACTIVITY = "roadOrders"
if DelEcon.addActivity then DelEcon.addActivity(DelRoads.ORDER_ACTIVITY, "IGUI_DelRoads_OrderActivity") end

DelRoads.TROWEL = "Base.MasonsTrowel"
DelRoads.MIX = "DelRoads.AsphaltMix"

-- ---------------------------------------------------------------------------
-- Sandbox: read at the point of use, never at file scope (see E:\mods\CLAUDE.md).
-- ---------------------------------------------------------------------------

local function sandbox()
	return SandboxVars and SandboxVars.DelRoads or {}
end

function DelRoads.repairLastsDays()
	return math.max(1, tonumber(sandbox().RepairLastsDays) or 120)
end

function DelRoads.requireOrder()
	return sandbox().RequireOrder == true
end

-- Orders one organization may have in progress at once (0 = no limit), so
-- that one contractor cannot take them all and sit on them.
function DelRoads.maxOrdersPerHall()
	return math.max(0, math.floor(tonumber(sandbox().MaxOrdersPerHall) or 2))
end

function DelRoads.repairTime()
	return math.max(1, math.floor(tonumber(sandbox().RepairTime) or 150))
end

-- Tyre wear on cracks (DR_Tyres.lua): below this speed nothing happens.
DelRoads.TYRE_MIN_SPEED = 20
DelRoads.TYRE_IDS = { "TireFrontLeft", "TireFrontRight", "TireRearLeft", "TireRearRight" }

function DelRoads.tyreWearOn()
	return sandbox().TyreWear ~= false and DelRoads.tyreWearRate() > 0
end

function DelRoads.tyreWearRate()
	return math.max(0, tonumber(sandbox().TyreWearRate) or 1)
end

-- Chance per check (twice a second) of one condition point off one tyre:
-- at 60 km/h and rate 1 about 3 points a minute of driving on cracks.
function DelRoads.tyreWearChance(speed)
	return 0.025 * DelRoads.tyreWearRate() * speed / 60
end

-- ---------------------------------------------------------------------------
-- Tiles and buckets
-- ---------------------------------------------------------------------------

function DelRoads.tileKey(x, y, z)
	return tostring(math.floor(x)) .. "," .. tostring(math.floor(y)) .. "," .. tostring(math.floor(z))
end

function DelRoads.parseTileKey(key)
	local x, y, z = string.match(tostring(key or ""), "^(-?%d+),(-?%d+),(-?%d+)$")
	if not x then return nil end
	return tonumber(x), tonumber(y), tonumber(z)
end

function DelRoads.bucketOf(x, y)
	return math.floor(x / DelRoads.BUCKET), math.floor(y / DelRoads.BUCKET)
end

function DelRoads.bucketKey(bx, by)
	return tostring(bx) .. "," .. tostring(by)
end

function DelRoads.today()
	return math.floor(getGameTime():getWorldAgeHours() / 24)
end

-- Game calendar. Orders keep moments as world age hours (createdAt,
-- finishedAt); the date is rebuilt from today's game date minus the hours
-- passed since then. Days from 1970-01-01 and back (H. Hinnant's algorithms).
local function daysFromCivil(y, m, d)
	if m <= 2 then y = y - 1 end
	local era = math.floor(y / 400)
	local yoe = y - era * 400
	local mp = (m + 9) % 12
	local doy = math.floor((153 * mp + 2) / 5) + d - 1
	local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
	return era * 146097 + doe - 719468
end

local function civilFromDays(z)
	z = z + 719468
	local era = math.floor(z / 146097)
	local doe = z - era * 146097
	local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
	local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
	local mp = math.floor((5 * doy + 2) / 153)
	local d = doy - math.floor((153 * mp + 2) / 5) + 1
	local m = mp < 10 and mp + 3 or mp - 9
	local y = yoe + era * 400
	if m <= 2 then y = y + 1 end
	return y, m, d
end

function DelRoads.nowHours()
	return getGameTime():getWorldAgeHours()
end

-- "dd.mm.yy hh:mm" of a world age hour; withTime false - the date only.
function DelRoads.formatHours(hours, withTime)
	if type(hours) ~= "number" then return "-" end
	local gt = getGameTime()
	local nowMin = daysFromCivil(gt:getYear(), gt:getMonth() + 1, gt:getDay() + 1) * 1440
		+ gt:getHour() * 60 + gt:getMinutes()
	local thenMin = math.floor(nowMin - (gt:getWorldAgeHours() - hours) * 60 + 0.5)
	local days = math.floor(thenMin / 1440)
	local y, m, d = civilFromDays(days)
	local text = string.format("%02d.%02d.%02d", d, m, y % 100)
	if withTime == false then return text end
	local rest = thenMin - days * 1440
	return text .. string.format(" %02d:%02d", math.floor(rest / 60), rest % 60)
end

-- Moment of an order event: exact hours, or the bare game day kept by
-- orders made before (no time then). Returns hours, hasTime.
function DelRoads.orderMoment(order, which)
	local exact = order[which .. "At"]
	if type(exact) == "number" then return exact, true end
	local day = order[which == "created" and "created" or "finished"]
	if type(day) == "number" then return day * 24, false end
	return nil, false
end

-- Index of the first crack sprite attached to the floor, or nil.
function DelRoads.crackIndex(floor)
	if not floor then return nil end
	local sprites = floor:getAttachedAnimSprite()
	if not sprites then return nil end
	for i = 0, sprites:size() - 1 do
		local sprite = sprites:get(i):getParentSprite()
		local name = sprite and sprite:getName()
		if name and string.sub(name, 1, #DelRoads.CRACK_PREFIX) == DelRoads.CRACK_PREFIX then return i end
	end
	return nil
end

function DelRoads.hasCracks(square)
	return square ~= nil and DelRoads.crackIndex(square:getFloor()) ~= nil
end

-- ---------------------------------------------------------------------------
-- Who may mend: staff or head of an organization with the road repair
-- activity, or an admin
-- ---------------------------------------------------------------------------

-- A Delirium Economy without activities: every organization counts, as before.
local function isRoadService(hall)
	if not DelEcon.hasActivity then return true end
	return DelEcon.hasActivity(hall, DelRoads.ACTIVITY)
end

local function givesOrders(hall)
	if not DelEcon.hasActivity then return true end
	return DelEcon.hasActivity(hall, DelRoads.ORDER_ACTIVITY)
end

local function isStaff(hall, player)
	return type(hall) == "table" and type(hall.staff) == "table" and hall.staff[player:getUsername()] ~= nil
end

-- Staff, mayor or admin of this hall, if it is a road service.
function DelRoads.isOfficial(hall, player)
	if not hall or not player or not isRoadService(hall) then return false end
	return DelEcon.canManage(hall, player) or isStaff(hall, player)
end

function DelRoads.isAnyOfficial(player)
	if not player then return false end
	if DelShops.hasAdminRights(player) then return true end
	local state = DelEcon.getState()
	for _, id in ipairs(DelEcon.hallIds(state)) do
		if DelRoads.isOfficial(state.halls[id], player) then return true end
	end
	return false
end

-- Mayor or admin of this hall, if it has the work orders activity.
function DelRoads.canOrder(hall, player)
	if not hall or not player or not givesOrders(hall) then return false end
	return DelEcon.canManage(hall, player)
end

-- Hall ids this player may give work orders for.
function DelRoads.managedHalls(player)
	local out = {}
	local state = DelEcon.getState()
	for _, id in ipairs(DelEcon.hallIds(state)) do
		if DelRoads.canOrder(state.halls[id], player) then table.insert(out, id) end
	end
	return out
end

-- Mayor or staff of this hall by appointment; admin rights do not count,
-- since an admin "manages" every hall. Only in a road service.
function DelRoads.isMember(hall, player)
	if not hall or not player or not isRoadService(hall) then return false end
	return DelEcon.isMayorOf(hall, player) or isStaff(hall, player)
end

-- ---------------------------------------------------------------------------
-- Work orders. A City Hall (the customer) orders a stretch of road mended
-- for a price; staff of another hall (the contractor) accept it, mend it and
-- report it done, and the price goes from the customer's treasury to the
-- contractor's (DelEcon.hallTransfer). The contractor's mayor pays the staff.
-- ---------------------------------------------------------------------------

DelRoads.OPEN = "open"
DelRoads.ACCEPTED = "accepted"
DelRoads.DONE = "done"

-- orders = { nextId, list = { [id] = { hall (customer), title, x1, y1, x2, y2,
--   price, by, created / finished (game day), createdAt / finishedAt (world
--   age hours), status, contractor (hall id),
--   acceptedBy, doneBy, done (tiles mended in it) } } }
function DelRoads.getOrders()
	local orders = ModData.get(DelRoads.ORDERS_KEY)
	if type(orders) ~= "table" or type(orders.list) ~= "table" then return nil end
	return orders
end

function DelRoads.orderContains(order, x, y)
	return x >= order.x1 and x <= order.x2 and y >= order.y1 and y <= order.y2
end

local STATUS_ORDER = { open = 1, accepted = 0, done = 2 }

-- Ids: accepted, then open, then done; by number within each.
function DelRoads.orderIds(orders)
	local ids = {}
	if not orders then return ids end
	for id, _ in pairs(orders.list) do table.insert(ids, id) end
	table.sort(ids, function(a, b)
		local sa = STATUS_ORDER[orders.list[a].status] or 3
		local sb = STATUS_ORDER[orders.list[b].status] or 3
		if sa ~= sb then return sa < sb end
		return (tonumber(a) or 0) < (tonumber(b) or 0)
	end)
	return ids
end

-- Halls this player could accept the order for: member, not the customer.
function DelRoads.contractorHalls(order, player)
	local out = {}
	local state = DelEcon.getState()
	for _, id in ipairs(DelEcon.hallIds(state)) do
		if id ~= order.hall and DelRoads.isMember(state.halls[id], player) then table.insert(out, id) end
	end
	return out
end

-- Staff, mayor or admin of the hall that took the order.
function DelRoads.isContractor(order, player)
	return order.status == DelRoads.ACCEPTED
		and DelRoads.isOfficial(DelEcon.getHall(DelEcon.getState(), order.contractor), player)
end

-- Orders this hall has accepted and not finished yet.
function DelRoads.ordersInProgress(hallId)
	local n = 0
	local orders = DelRoads.getOrders()
	if not orders or not hallId then return n end
	for _, order in pairs(orders.list) do
		if order.status == DelRoads.ACCEPTED and order.contractor == hallId then n = n + 1 end
	end
	return n
end

function DelRoads.hallAtLimit(hallId)
	local max = DelRoads.maxOrdersPerHall()
	return max > 0 and DelRoads.ordersInProgress(hallId) >= max
end

-- Accepted orders covering the tile that this player works on.
function DelRoads.ordersAt(player, x, y)
	local out = {}
	local orders = DelRoads.getOrders()
	if not orders then return out end
	for _, id in ipairs(DelRoads.orderIds(orders)) do
		local order = orders.list[id]
		if DelRoads.orderContains(order, x, y) and DelRoads.isContractor(order, player) then
			table.insert(out, id)
		end
	end
	return out
end

-- nil when the player may mend this tile, otherwise a translation key.
function DelRoads.whyNot(player, x, y)
	if not DelRoads.isAnyOfficial(player) then return "IGUI_DelRoads_NotStaff" end
	if DelRoads.requireOrder() and not DelShops.hasAdminRights(player) and #DelRoads.ordersAt(player, x, y) == 0 then
		return "IGUI_DelRoads_NeedOrder"
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- Materials: a trowel and a bag of asphalt mix (a drainable, UseDelta 0.0666 =
-- 15 tiles; the bar shows what is left).
-- ---------------------------------------------------------------------------

local function notEmpty(item)
	return item:getCurrentUsesFloat() > 0
end

function DelRoads.findTrowel(inventory)
	return inventory:getFirstTypeRecurse(DelRoads.TROWEL)
end

function DelRoads.findMix(inventory)
	return inventory:getFirstTypeEvalRecurse(DelRoads.MIX, notEmpty)
end

-- nil when everything is there, otherwise a translation key.
function DelRoads.missingMaterial(player)
	local inventory = player:getInventory()
	if not DelRoads.findTrowel(inventory) then return "IGUI_DelRoads_NeedTrowel" end
	if not DelRoads.findMix(inventory) then return "IGUI_DelRoads_NeedMix" end
	return nil
end
