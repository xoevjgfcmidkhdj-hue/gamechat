--[[
  Roblox MCP Bridge v0 (สำหรับ Delta)
  1) เชื่อมกับเซิร์ฟเวอร์ MCP บนเครื่องคุณ (ให้ AI สั่งงานผ่าน MCP ได้)
  2) เชื่อมสำเร็จ -> ขึ้นแจ้งเตือน "เชื่อมสำเร็จแล้ว" บนหน้าจอเกม
  3) สแกน+ดัมข้อมูลแมพภายใน TOTAL_SECONDS วินาที (อาหาร ยา อาวุธ บอส มอนสเตอร์ คลาส สเตมีนา โซน ฯลฯ) -> เซฟเป็นไฟล์ .txt ในโฟลเดอร์ workspace ของ executor
  ไม่เรียก RemoteEvent/RemoteFunction เอง ไม่แก้ของในเกม
  (ยกเว้นตอน AI สั่ง run_lua ซึ่งรันโค้ดที่ AI เขียนในเครื่องคุณ)
  ตัว hook จดบันทึกการยิง (LOG_GUN_CALLS) แค่จดชื่อเมธอดที่เกมเรียก แล้วส่งต่อตามปกติ ปิดได้ใน CFG
]]

local CFG = {
	PORT = 18765,                         -- ต้องตรงกับพอร์ตของเซิร์ฟเวอร์ (RBX_MCP_PORT)
	HOSTS = { "web" },                    -- ใช้เซิร์ฟเวอร์เว็บแชทบน Render (ไม่ต้องแก้)
	CONNECT_TIMEOUT = 90,                 -- วินาทีที่รอเซิร์ฟเวอร์ตอนเริ่ม
	TOTAL_SECONDS = 120,                  -- เวลาสแกน/ดัมทั้งหมด (2 นาที)
	PASS_SECONDS = 45,                    -- เวลาสูงสุดของการกวาดทั้งแมพรอบเดียว (ตู้ ไอเทม มอนสเตอร์ โซน ฯลฯ)
	STATIC_SECONDS = 75,                  -- เวลาสูงสุดของการสแกนโครงสร้างทั้งหมด (ส่วนที่เหลือใช้เก็บการเคลื่อนไหว)
	NPC_SAMPLES = 12,                     -- จำนวนมอนสเตอร์ใกล้ตัวที่บันทึกทุก 5 วินาที
	READ_DATA_MODULES = true,             -- อ่านโมดูลข้อมูลของเกม (ไอเทม/คลาส/บอส) ด้วย require ปิดถ้าเกมเด้ง
	OBSERVE_INTERVAL = 0.5,               -- ความถี่การเก็บตำแหน่ง/เลือด
	LOG_GUN_CALLS = true,                 -- จดบันทึกการเรียก Raycast/FireServer ของปืน (ปิดถ้าเกมเด้ง)
	POLL_INTERVAL = 2,
	DUMP_IF_NOT_CONNECTED = true,         -- เชื่อมไม่ได้ก็ยังสแกนเก็บไฟล์ในเครื่อง
	MAX_ITEMS = 500,                      -- จำนวนรายการสูงสุดต่อหมวด
	MAX_TREE_LINES = 1500,
	FOLDER = "MCP_Dump",
	UPLOAD_CHUNK = 200000,
}

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local StarterGui = game:GetService("StarterGui")
local RS = game:GetService("ReplicatedStorage")
local lp = Players.LocalPlayer

local genv = (getgenv and getgenv()) or _G
local okEnv, mainEnv = pcall(function() return getfenv(1) end)
if not okEnv or type(mainEnv) ~= "table" then mainEnv = genv end

-- รันซ้ำได้: รอบใหม่จะแทนรอบเก่า (รอบเก่าหยุดเอง)
local runId = os.clock()
genv.__MCP_RUN = runId
local function alive() return genv.__MCP_RUN == runId end

------------------------------------------------------------------ ตัวช่วยทั่วไป
local T0 = os.clock()
local function log(s)
	print(string.format("[MCP %5.1f] %s", os.clock() - T0, tostring(s)))
end

local function guiParent()
	local ok, p = pcall(function() return gethui and gethui() end)
	if ok and p then return p end
	local ok2, c = pcall(function() return game:GetService("CoreGui") end)
	if ok2 and c then return c end
	return lp:WaitForChild("PlayerGui")
end

local function notify(title, text, dur)
	dur = dur or 6
	pcall(function()
		StarterGui:SetCore("SendNotification", { Title = title, Text = text, Duration = dur })
	end)
	pcall(function()
		local gui = Instance.new("ScreenGui")
		gui.Name = "MCPBridgeToast"
		gui.ResetOnSpawn = false
		gui.DisplayOrder = 999999
		gui.IgnoreGuiInset = true
		gui.Parent = guiParent()
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(0, 380, 0, 52)
		lbl.Position = UDim2.new(0.5, -190, 0, 14)
		lbl.BackgroundColor3 = Color3.fromRGB(18, 22, 30)
		lbl.BackgroundTransparency = 0.08
		lbl.TextColor3 = Color3.fromRGB(255, 255, 255)
		lbl.Font = Enum.Font.SourceSansBold
		lbl.TextSize = 22
		lbl.TextWrapped = true
		lbl.Text = text
		lbl.Parent = gui
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 10)
		corner.Parent = lbl
		task.delay(dur, function() gui:Destroy() end)
	end)
end

local function p3(v)
	if not v then return "n/a" end
	return string.format("(%.1f, %.1f, %.1f)", v.X, v.Y, v.Z)
end

local function attrs(inst)
	local ok, t = pcall(function() return inst:GetAttributes() end)
	if not ok or type(t) ~= "table" then return "" end
	local parts = {}
	for k, v in pairs(t) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
	table.sort(parts)
	local s = table.concat(parts, ", ")
	if #s > 400 then s = string.sub(s, 1, 400) .. "..." end
	return s
end

local FLAGS = { "atm", "bank", "shop", "store", "buy", "sell", "seed", "soil", "dirt", "plant", "rent", "house",
	"garage", "dealer", "car", "vehicle", "gun", "weapon", "ammo", "heal", "hospital", "revive", "medic",
	"money", "cash", "withdraw", "deposit" }
local function flagOf(s)
	if not s or s == "" then return nil end
	local l = string.lower(s)
	for _, k in ipairs(FLAGS) do
		if string.find(l, k, 1, true) then return k end
	end
	return nil
end

------------------------------------------------------------------ หมวดคำสำคัญ (อาหาร ยา อาวุธ บอส มอนสเตอร์ คลาส ฯลฯ)
-- แต่ละหมวด: { ชื่อหมวด, {คำที่พบเป็นส่วนหนึ่งของชื่อ}, {คำที่ต้องเป็นคำเต็ม} }
local CATS = {
	{ "boss", { "boss", "titan", "overlord", "raid" }, { "giant" } },
	{ "monster", { "monster", "zombie", "zomb", "enemy", "enemies", "creature", "demon", "skeleton", "ghost",
		"spider", "wolf", "bandit", "mutant", "infected", "beast", "dragon", "slime", "goblin", "undead",
		"vampire", "alien" }, { "mob", "mobs", "orc", "bear" } },
	{ "medicine", { "medkit", "medic", "bandage", "pill", "heal", "syringe", "antidote", "potion", "vaccine",
		"first aid", "firstaid", "painkiller", "adrenaline", "antibiotic", "gauze", "morphine", "elixir",
		"tonic", "remedy" }, { "med", "meds", "drug", "drugs", "aid", "cure" } },
	{ "food", { "food", "burger", "pizza", "apple", "bread", "meat", "fruit", "soda", "cola", "juice", "milk",
		"water", "coffee", "candy", "chocolate", "snack", "sandwich", "cake", "cookie", "soup", "noodle",
		"fish", "steak", "cheese", "chips", "bottle", "drink", "ration", "canned", "beans", "energy drink",
		"banana", "orange", "carrot", "potato", "tomato", "sausage", "hotdog", "hot dog", "taco", "donut",
		"tuna", "jerky", "cereal", "grocery", "meal", "vegetable", "berry", "mushroom" },
		{ "eat", "rice", "pie", "tea", "egg", "eggs", "corn", "ham", "jam" } },
	{ "weapon", { "weapon", "rifle", "pistol", "shotgun", "smg", "sniper", "revolver", "knife", "sword",
		"machete", "hammer", "crowbar", "katana", "spear", "grenade", "glock", "uzi", "dagger", "taser",
		"flamethrower", "launcher", "cannon", "machinegun", "firearm", "blade", "handgun", "minigun",
		"bazooka", "railgun", "crossbow", "ak47", "m4a1", "mp5", "musket" },
		{ "gun", "guns", "bat", "axe", "bow", "club", "scar", "bomb", "m4", "ak", "awp", "rpg", "staff", "wand" } },
	{ "class", { "class", "archetype", "profession", "loadout" }, { "job", "jobs", "role", "roles" } },
	{ "farm", { "plant", "seed", "soil", "crop", "harvest", "farm", "garden", "fertilizer", "sprinkler",
		"greenhouse", "watering" }, { "pot", "pots", "dirt", "grow" } },
	{ "shop", { "shop", "store", "merchant", "vendor", "dealer", "market", "trader", "blacksmith", "pharmacy",
		"dispenser", "vending", "kiosk" }, { "atm", "bank", "buy", "sell" } },
	{ "vehicle", { "vehicle", "truck", "motorcycle", "helicopter", "jeep", "sedan", "taxi", "ambulance",
		"tractor" }, { "car", "cars", "van", "bus", "bike", "boat", "jet" } },
	{ "currency", { "money", "cash", "coin", "currency", "bucks", "credits" },
		{ "gem", "gems", "gold", "token", "tokens", "credit" } },
	{ "loot", { "loot", "crate", "chest", "airdrop", "supply", "pickup", "drop", "stash" }, {} },
}

-- ค่าสถานะที่เกี่ยวกับสเตมีนา/เลือด/ความหิว ฯลฯ
local STAT_KW = { "stamina", "stam", "sprint", "energy", "endurance", "fatigue", "hunger", "hungry", "thirst",
	"oxygen", "stun", "bleed", "sanity", "infect", "temperature", "armor", "shield", "downed", "knock", "mana",
	"health", "hp", "ammo", "level", "exp", "xp" }
-- วัตถุที่บอกโซนต่างๆ (เซฟโซน สปอว์น ประตูวาร์ป ฯลฯ)
local ZONE_KW = { "safezone", "safe zone", "safe_zone", "greenzone", "green zone", "safe", "region", "barrier",
	"killbrick", "killpart", "lava", "trigger", "teleport", "portal", "checkpoint", "hitbox", "arena", "border",
	"combat zone", "pvp", "spawn" }
-- ModuleScript ที่น่าจะเก็บข้อมูลของเกม (ไอเทม คลาส บอส ร้านค้า ฯลฯ)
local DATA_KW = { "item", "food", "med", "weapon", "class", "stat", "loot", "shop", "boss", "mob", "enemy",
	"monster", "recipe", "craft", "setting", "upgrade", "skill", "ability", "config", "data" }

local statCache, zoneCache, dataCache, catCache = {}, {}, {}, {}

local function cachedMatch(cache, list, name)
	local r = cache[name]
	if r == nil then
		r = false
		local l = string.lower(name)
		for _, k in ipairs(list) do
			if string.find(l, k, 1, true) then
				r = k
				break
			end
		end
		cache[name] = r
	end
	return r
end

local function normName(s)
	local sp = string.gsub(s, "(%l)(%u)", "%1 %2")
	local low = string.lower(sp)
	local spaced = " " .. string.gsub(low, "[^%a%d]+", " ") .. " "
	return low, spaced
end

local function catOf(name)
	if type(name) ~= "string" or name == "" then return nil end
	local c = catCache[name]
	if c ~= nil then return c or nil end
	local res = false
	local low, spaced = normName(name)
	for _, cat in ipairs(CATS) do
		for _, kw in ipairs(cat[2]) do
			if string.find(low, kw, 1, true) then
				res = cat[1]
				break
			end
		end
		if res then break end
		for _, kw in ipairs(cat[3]) do
			if string.find(spaced, " " .. kw .. " ", 1, true) then
				res = cat[1]
				break
			end
		end
		if res then break end
	end
	catCache[name] = res
	return res or nil
end

-- require ModuleScript แบบมีเวลาจำกัด (ไม่ให้ค้างถ้าโมดูลรออะไรอยู่)
local function safeRequire(m)
	local result, done, okR = nil, false, false
	task.spawn(function()
		local ok2, r = pcall(require, m)
		okR = ok2
		result = r
		done = true
	end)
	local t = os.clock()
	while not done and os.clock() - t < 3 do task.wait(0.05) end
	if not done then return false, "timeout (3s)" end
	return okR, result
end

-- ปริ้นตารางข้อมูลเป็นบรรทัดเยื้อง (ใช้กับโมดูลข้อมูลของเกม)
local function dumpValue(v, name, depth, out, budget, seen)
	if budget.n >= budget.max then return end
	budget.n = budget.n + 1
	local pad = string.rep("  ", depth)
	local t = typeof(v)
	if t == "table" then
		if seen[v] then
			out[#out + 1] = pad .. name .. " = <cycle>"
			return
		end
		if depth >= 4 then
			out[#out + 1] = pad .. name .. " = {...}"
			return
		end
		seen[v] = true
		out[#out + 1] = pad .. name .. " = {"
		local keys = {}
		for k in pairs(v) do keys[#keys + 1] = k end
		table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
		for i, k in ipairs(keys) do
			if i > 150 then
				out[#out + 1] = pad .. "  ... +" .. (#keys - 150) .. " more keys"
				break
			end
			dumpValue(v[k], tostring(k), depth + 1, out, budget, seen)
		end
		seen[v] = nil
		out[#out + 1] = pad .. "}"
	elseif t == "string" then
		out[#out + 1] = pad .. name .. " = " .. string.format("%q", string.sub(v, 1, 120))
	elseif t == "function" then
		out[#out + 1] = pad .. name .. " = <function>"
	elseif t == "Instance" then
		out[#out + 1] = pad .. name .. " = Instance<" .. v.ClassName .. "> " .. v.Name
	else
		out[#out + 1] = pad .. name .. " = " .. tostring(v)
	end
end

local function posOf(inst)
	local p = inst
	for _ = 1, 5 do
		if p == nil then break end
		if p:IsA("BasePart") then return p.Position end
		if p:IsA("Attachment") then return p.WorldPosition end
		if p:IsA("Model") then
			local ok, cf = pcall(function() return p:GetPivot() end)
			if ok and cf then return cf.Position end
		end
		p = p.Parent
	end
	return nil
end

local function ser(v, depth, seen)
	depth = depth or 0
	seen = seen or {}
	local t = typeof(v)
	if t == "string" then
		return string.format("%q", v)
	elseif t == "number" or t == "boolean" or t == "nil" then
		return tostring(v)
	elseif t == "Instance" then
		local ok, n = pcall(function() return v:GetFullName() end)
		return "Instance<" .. v.ClassName .. ">" .. (ok and (" " .. n) or "")
	elseif t == "table" then
		if seen[v] then return "<cycle>" end
		if depth >= 3 then return "{...}" end
		seen[v] = true
		local parts, n = {}, 0
		for k, val in pairs(v) do
			n = n + 1
			if n > 50 then
				parts[#parts + 1] = "..."
				break
			end
			parts[#parts + 1] = "[" .. ser(k, depth + 1, seen) .. "]=" .. ser(val, depth + 1, seen)
		end
		seen[v] = nil
		return "{" .. table.concat(parts, ", ") .. "}"
	else
		return t .. "(" .. tostring(v) .. ")"
	end
end

local TREE_CAPS = { 60, 30, 15, 8 }
local function treeLines(root, maxDepth, maxLines)
	local lines = {}
	local function walk(inst, depth)
		if #lines >= maxLines then return end
		local kids = inst:GetChildren()
		lines[#lines + 1] = string.rep("  ", depth) .. inst.Name .. " [" .. inst.ClassName .. "] (" .. #kids .. ")"
		if depth >= maxDepth then return end
		local cap = TREE_CAPS[depth + 1] or 5
		local shown = 0
		local hidden = {}
		for _, k in ipairs(kids) do
			if shown < cap then
				shown = shown + 1
				walk(k, depth + 1)
			else
				hidden[k.ClassName] = (hidden[k.ClassName] or 0) + 1
			end
		end
		local parts = {}
		for cn, n in pairs(hidden) do parts[#parts + 1] = cn .. "x" .. n end
		if #parts > 0 then
			table.sort(parts)
			lines[#lines + 1] = string.rep("  ", depth + 1) .. "... hidden: " .. table.concat(parts, ", ")
		end
	end
	walk(root, 0)
	return lines
end

local function resolvePath(path)
	local cur = game
	local first = true
	for seg in string.gmatch(path, "[^%.]+") do
		if first and seg == "game" then
			first = false
		else
			first = false
			local nxt = cur:FindFirstChild(seg)
			if not nxt and cur == game then
				pcall(function() nxt = game:GetService(seg) end)
			end
			if not nxt then return nil, "not found at segment: " .. seg end
			cur = nxt
		end
	end
	return cur
end

------------------------------------------------------------------ HTTP
local reqFn = request or http_request or (syn and syn.request) or (http and http.request) or (fluxus and fluxus.request)
local BASE = nil

local function http(method, path, body)
	if not reqFn or not BASE then return nil, "no request function or no base url" end
	local ok, res = pcall(reqFn, {
		Url = BASE .. path,
		Method = method,
		Headers = { ["Content-Type"] = "application/json" },
		Body = body,
	})
	if not ok then return nil, tostring(res) end
	if type(res) ~= "table" then return nil, "bad response" end
	local code = res.StatusCode or 0
	if code ~= 200 then return nil, "HTTP " .. tostring(code) .. " " .. tostring(res.StatusMessage or "") end
	return res.Body or ""
end

local function jenc(t)
	local ok, s = pcall(function() return HttpService:JSONEncode(t) end)
	if ok then return s end
	-- ข้อความมีไบต์แปลกๆ: ลดเหลือ ASCII แล้วลองใหม่
	local function clean(v)
		if type(v) == "string" then return (string.gsub(v, "[^\n\t\32-\126]", "?")) end
		if type(v) == "table" then
			local r = {}
			for k, x in pairs(v) do r[k] = clean(x) end
			return r
		end
		return v
	end
	local ok2, s2 = pcall(function() return HttpService:JSONEncode(clean(t)) end)
	if ok2 then return s2 end
	return nil
end

local function capabilities()
	local names = { "request", "http_request", "writefile", "makefolder", "isfolder", "loadstring", "decompile",
		"hookmetamethod", "newcclosure", "checkcaller", "getnamecallmethod", "getgc", "getconnections",
		"setfenv", "gethui", "identifyexecutor" }
	local t = {}
	for _, n in ipairs(names) do
		local ok, v = pcall(function() return mainEnv[n] end)
		t[n] = (ok and v ~= nil) and true or false
	end
	return t
end

local function execName()
	local ok, a, b = pcall(function() return identifyexecutor() end)
	if ok then return tostring(a) .. " " .. tostring(b or "") end
	return "unknown"
end

local function tryConnect()
	for _, host in ipairs(CFG.HOSTS) do
		BASE = "__SERVER__/api/b/__CODE__"
		local body, err = http("GET", "/ping")
		if body then
			log("เชื่อมได้ที่ " .. BASE)
			return true
		end
		log("ต่อ " .. BASE .. " ไม่ได้: " .. tostring(err))
	end
	BASE = nil
	return false
end

local function hello()
	local s = jenc({
		executor = execName(),
		placeId = game.PlaceId,
		gameId = game.GameId,
		jobId = game.JobId,
		player = lp.Name,
		userId = lp.UserId,
		capabilities = capabilities(),
	})
	if s then http("POST", "/hello", s) end
end

------------------------------------------------------------------ รันโค้ดที่ AI สั่ง
local function execLua(code)
	if type(code) ~= "string" then return "no code" end
	local buf = {}
	local function cap(...)
		local a = table.pack(...)
		local parts = {}
		for i = 1, a.n do parts[i] = tostring(a[i]) end
		buf[#buf + 1] = table.concat(parts, "\t")
	end
	local fn, err = loadstring(code)
	if not fn then return "COMPILE ERROR: " .. tostring(err) end
	local env = setmetatable({ print = cap, warn = cap }, { __index = mainEnv })
	local okSet = pcall(setfenv, fn, env)
	local res = table.pack(pcall(fn))
	local out = {}
	if not okSet then out[#out + 1] = "(note: print capture unavailable here, use return)" end
	if #buf > 0 then out[#out + 1] = table.concat(buf, "\n") end
	if not res[1] then
		out[#out + 1] = "RUNTIME ERROR: " .. tostring(res[2])
	elseif res.n > 1 then
		local rs = {}
		for i = 2, res.n do rs[#rs + 1] = ser(res[i]) end
		out[#out + 1] = "RETURN: " .. table.concat(rs, ", ")
	end
	if #out == 0 then return "(ok, no output)" end
	local s = table.concat(out, "\n")
	if #s > 150000 then s = string.sub(s, 1, 150000) .. "\n...(truncated)" end
	return s
end

------------------------------------------------------------------ สแกน: ผู้เล่น
local function scanPlayers()
	local L = {}
	local function add(s) L[#L + 1] = s end
	add("Players in server: " .. #Players:GetPlayers() .. " | MaxPlayers=" .. Players.MaxPlayers)
	local okT, teams = pcall(function() return game:GetService("Teams"):GetTeams() end)
	if okT then
		for _, t in ipairs(teams) do add("Team: " .. t.Name .. " color=" .. tostring(t.TeamColor)) end
	end
	add("")
	for _, p in ipairs(Players:GetPlayers()) do
		add("Player: " .. p.Name .. " (" .. p.DisplayName .. ") UserId=" .. p.UserId .. (p == lp and " [ME]" or ""))
		add("  Team=" .. (p.Team and p.Team.Name or "none") .. " AccountAge=" .. p.AccountAge)
		local pa = attrs(p)
		if pa ~= "" then add("  PlayerAttrs: " .. pa) end
		local ch = p.Character
		if ch then
			local hum = ch:FindFirstChildOfClass("Humanoid")
			local hrp = ch:FindFirstChild("HumanoidRootPart")
			if hum then
				add(string.format("  Humanoid: HP=%.1f/%.1f WalkSpeed=%.1f JumpPower=%.1f JumpHeight=%.1f State=%s Sit=%s RigType=%s",
					hum.Health, hum.MaxHealth, hum.WalkSpeed, hum.JumpPower, hum.JumpHeight,
					tostring(hum:GetState()), tostring(hum.Sit), tostring(hum.RigType)))
				if hum.SeatPart then add("  SeatPart: " .. hum.SeatPart:GetFullName()) end
			else
				add("  (no Humanoid)")
			end
			if hrp then add("  Pos=" .. p3(hrp.Position) .. " Velocity=" .. p3(hrp.AssemblyLinearVelocity)) end
			local ca = attrs(ch)
			if ca ~= "" then add("  CharacterAttrs: " .. ca) end
			local held = {}
			for _, c in ipairs(ch:GetChildren()) do
				if c:IsA("Tool") then held[#held + 1] = c.Name end
			end
			add("  HeldTools: " .. table.concat(held, ", "))
		else
			add("  (no Character)")
		end
		local bp = p:FindFirstChildOfClass("Backpack")
		if bp then
			local names = {}
			for _, c in ipairs(bp:GetChildren()) do names[#names + 1] = c.Name end
			add("  Backpack: " .. table.concat(names, ", "))
		end
		local ls = p:FindFirstChild("leaderstats")
		if ls then
			for _, c in ipairs(ls:GetChildren()) do
				local okV, v = pcall(function() return c.Value end)
				add("  leaderstats." .. c.Name .. " = " .. (okV and tostring(v) or "?"))
			end
		end
		for _, c in ipairs(p:GetChildren()) do
			local n = c.Name
			if n ~= "Backpack" and n ~= "PlayerGui" and n ~= "PlayerScripts" and n ~= "StarterGear" and n ~= "leaderstats" then
				add("  PlayerChild: " .. n .. " [" .. c.ClassName .. "]")
				local cnt = 0
				for _, d in ipairs(c:GetDescendants()) do
					local okV, v = pcall(function() return d.Value end)
					if okV and d:IsA("ValueBase") then
						cnt = cnt + 1
						if cnt <= 30 then add("    " .. d:GetFullName() .. " = " .. tostring(v)) end
					end
				end
			end
		end
		add("")
	end
	return table.concat(L, "\n")
end

------------------------------------------------------------------ สแกน: รอบเดียวผ่านทั้งแมพ
local VALUE_CLASSES = {
	IntValue = true, NumberValue = true, StringValue = true, BoolValue = true, ObjectValue = true,
	Vector3Value = true, CFrameValue = true, Color3Value = true, BrickColorValue = true,
}
local REMOTE_CLASSES = { RemoteEvent = true, RemoteFunction = true, BindableEvent = true, BindableFunction = true,
	UnreliableRemoteEvent = true }
local PART_CLASSES = { Part = true, MeshPart = true, UnionOperation = true, WedgePart = true,
	SpawnLocation = true, TrussPart = true }
local ITEM_ORDER = { "weapon", "food", "medicine", "uncategorized", "currency", "loot", "farm", "shop",
	"vehicle", "class", "boss", "monster" }

local function toolLine(d)
	local vals = {}
	local scriptsN = 0
	for _, c in ipairs(d:GetChildren()) do
		local ccn = c.ClassName
		if VALUE_CLASSES[ccn] then
			local okV, v = pcall(function() return c.Value end)
			if #vals < 12 then vals[#vals + 1] = c.Name .. "=" .. (okV and tostring(v) or "?") end
		elseif ccn == "LocalScript" or ccn == "Script" or ccn == "ModuleScript" then
			scriptsN = scriptsN + 1
		end
	end
	local par = d.Parent
	return string.format("%s | Parent=%s Attrs{%s} Values{%s} Scripts=%d Handle=%s CanBeDropped=%s",
		d:GetFullName(), par and par.Name or "none", attrs(d), table.concat(vals, ", "), scriptsN,
		tostring(d:FindFirstChild("Handle") ~= nil), tostring(d.CanBeDropped))
end

local function contLine(d, cat)
	local kids = d:GetChildren()
	local names = {}
	for i, c in ipairs(kids) do
		if i > 60 then
			names[#names + 1] = "..."
			break
		end
		names[#names + 1] = c.Name
	end
	return string.format("[%s] %s (%s) children(%d): %s | Attrs{%s}",
		cat, d:GetFullName(), d.ClassName, #kids, table.concat(names, ", "), attrs(d))
end

local function mobLine(d, cat)
	local hum = d:FindFirstChildOfClass("Humanoid")
	return string.format("[%s] %s | Humanoid=%s Pos=%s Attrs{%s}",
		cat, d:GetFullName(), tostring(hum ~= nil), p3(posOf(d)), attrs(d))
end

local function zoneLine(d, kind)
	local sz = ""
	if PART_CLASSES[d.ClassName] then
		sz = " Size=" .. p3(d.Size) .. " CanCollide=" .. tostring(d.CanCollide) ..
			" Transparency=" .. string.format("%.2f", d.Transparency)
	end
	return "[" .. kind .. "] " .. d:GetFullName() .. " [" .. d.ClassName .. "] Pos=" .. p3(posOf(d)) ..
		sz .. " Attrs{" .. attrs(d) .. "}"
end

local function scanPass(deadline, shared)
	local MAX = CFG.MAX_ITEMS
	local lists = {
		prompts_flag = {}, prompts = {}, clicks_flag = {}, clicks = {},
		seats = {}, npcs = {}, remotes = {}, values = {}, billboards = {},
		stats = {}, mobs = {}, zones = {}, spawns = {},
	}
	local totals = { prompts = 0, clicks = 0, seats = 0, npcs = 0, remotes = 0, values = 0, billboards = 0,
		stats = 0, mobs = 0, zones = 0, spawns = 0 }
	local toolsByCat, toolCounts = {}, {}
	local contByCat, contCounts = {}, {}
	local npcRefs, dataMods = {}, {}
	local classCount = {}
	local truncated = false
	local counter = 0
	local W = game:GetService("Workspace")

	local function put(listName, key, line)
		totals[key] = totals[key] + 1
		local l = lists[listName]
		if #l < MAX then l[#l + 1] = line end
	end

	local function putKeyed(store, counts, key, line, cap)
		counts[key] = (counts[key] or 0) + 1
		local l = store[key]
		if not l then
			l = {}
			store[key] = l
		end
		if #l < cap then l[#l + 1] = line end
	end

	local function visitRoot(root, countClasses, allowMods)
		for _, d in ipairs(root:GetDescendants()) do
			counter = counter + 1
			if counter % 2500 == 0 then
				task.wait()
				if os.clock() > deadline or not alive() then
					truncated = true
					return
				end
			end
			local cn = d.ClassName
			if countClasses then classCount[cn] = (classCount[cn] or 0) + 1 end
			if PART_CLASSES[cn] then
				if cn == "SpawnLocation" then
					put("spawns", "spawns", string.format("%s | Pos=%s Enabled=%s Neutral=%s TeamColor=%s Duration=%s",
						d:GetFullName(), p3(d.Position), tostring(d.Enabled), tostring(d.Neutral),
						tostring(d.TeamColor), tostring(d.Duration)))
				else
					local zk = cachedMatch(zoneCache, ZONE_KW, d.Name)
					if zk then put("zones", "zones", zoneLine(d, zk)) end
				end
			elseif cn == "ProximityPrompt" then
				local par = d.Parent
				local flag = flagOf(d.ActionText) or flagOf(d.ObjectText) or flagOf(d:GetFullName())
					or catOf(d.ActionText) or catOf(d.ObjectText) or catOf(par and par.Name)
				local line = string.format("%s%s | Action=%q Object=%q Hold=%.1f Dist=%.1f Enabled=%s Key=%s LoS=%s | Pos=%s | PromptAttrs{%s} ParentAttrs{%s}",
					flag and ("[*" .. flag .. "] ") or "", d:GetFullName(), d.ActionText, d.ObjectText,
					d.HoldDuration, d.MaxActivationDistance, tostring(d.Enabled), tostring(d.KeyboardKeyCode),
					tostring(d.RequiresLineOfSight), p3(posOf(d)), attrs(d), par and attrs(par) or "")
				put(flag and "prompts_flag" or "prompts", "prompts", line)
			elseif cn == "ClickDetector" then
				local flag = flagOf(d:GetFullName())
				local par = d.Parent
				local line = string.format("%s%s | MaxDist=%.1f | Pos=%s | ParentAttrs{%s}",
					flag and ("[*" .. flag .. "] ") or "", d:GetFullName(), d.MaxActivationDistance,
					p3(posOf(d)), par and attrs(par) or "")
				put(flag and "clicks_flag" or "clicks", "clicks", line)
			elseif cn == "Seat" or cn == "VehicleSeat" then
				local model = d:FindFirstAncestorOfClass("Model")
				local occ = d.Occupant
				local extra = ""
				if cn == "VehicleSeat" then
					extra = string.format(" MaxSpeed=%.1f Torque=%.1f TurnSpeed=%.1f", d.MaxSpeed, d.Torque, d.TurnSpeed)
				end
				put("seats", "seats", string.format("%s [%s] Model=%s Occupant=%s Disabled=%s%s Pos=%s ModelAttrs{%s}",
					d:GetFullName(), cn, model and model:GetFullName() or "none",
					(occ and occ.Parent) and occ.Parent.Name or "none", tostring(d.Disabled), extra,
					p3(d.Position), model and attrs(model) or ""))
			elseif cn == "Humanoid" then
				local ch = d.Parent
				if ch and Players:GetPlayerFromCharacter(ch) == nil then
					if #npcRefs < 500 then npcRefs[#npcRefs + 1] = d end
					put("npcs", "npcs", string.format("%s | cat=%s HP=%.1f/%.1f WalkSpeed=%.1f Pos=%s Attrs{%s}",
						ch:GetFullName(), tostring(catOf(ch.Name)), d.Health, d.MaxHealth, d.WalkSpeed,
						p3(posOf(ch)), attrs(ch)))
				end
			elseif REMOTE_CLASSES[cn] then
				put("remotes", "remotes", d:GetFullName() .. " [" .. cn .. "]")
			elseif VALUE_CLASSES[cn] then
				local okV, v = pcall(function() return d.Value end)
				local vline = d:GetFullName() .. " [" .. cn .. "] = " .. (okV and tostring(v) or "?")
				put("values", "values", vline)
				if cachedMatch(statCache, STAT_KW, d.Name) then put("stats", "stats", vline) end
			elseif cn == "BillboardGui" then
				local adn = d.Adornee
				put("billboards", "billboards", string.format("%s | Adornee=%s Size=%s Enabled=%s MaxDist=%s",
					d:GetFullName(), adn and adn:GetFullName() or "none", tostring(d.Size), tostring(d.Enabled),
					tostring(d.MaxDistance)))
			elseif cn == "Tool" then
				local cat = catOf(d.Name) or "uncategorized"
				putKeyed(toolsByCat, toolCounts, cat, toolLine(d), 150)
			elseif cn == "Model" or cn == "Folder" or cn == "Configuration" then
				local nm = d.Name
				local cat = catOf(nm)
				if cat then
					if (cat == "boss" or cat == "monster") and cn == "Model" then
						put("mobs", "mobs", mobLine(d, cat))
					else
						putKeyed(contByCat, contCounts, cat, contLine(d, cat), 120)
					end
				end
				local zk = cachedMatch(zoneCache, ZONE_KW, nm)
				if zk == "spawn" then
					put("spawns", "spawns", contLine(d, "spawn-named"))
				elseif zk then
					put("zones", "zones", zoneLine(d, zk))
				end
			elseif cn == "ForceField" then
				put("zones", "zones", zoneLine(d, "forcefield"))
			elseif cn == "ModuleScript" then
				if allowMods and CFG.READ_DATA_MODULES and #dataMods < 60 and cachedMatch(dataCache, DATA_KW, d.Name) then
					dataMods[#dataMods + 1] = d
				end
			end
		end
	end

	visitRoot(W, true, true)
	if not truncated then visitRoot(RS, false, true) end
	if not truncated then visitRoot(Players, false, false) end
	if not truncated then pcall(function() visitRoot(game:GetService("StarterPack"), false, false) end) end
	if not truncated then pcall(function() visitRoot(game:GetService("ReplicatedFirst"), false, true) end) end

	shared.npcs = npcRefs
	shared.mods = dataMods

	local function section(title, list, total)
		local L = { "== " .. title .. " (total found: " .. total .. ", listed: " .. #list .. ") ==" }
		for _, s in ipairs(list) do L[#L + 1] = s end
		L[#L + 1] = ""
		return L
	end
	local function join(...)
		local out = {}
		for _, t in ipairs({ ... }) do
			for _, s in ipairs(t) do out[#out + 1] = s end
		end
		if truncated then out[#out + 1] = "!! scan truncated by time limit (PASS_SECONDS) !!" end
		return table.concat(out, "\n")
	end
	local function catSections(store, counts, prefix)
		local out = {}
		local done = {}
		local function emit(cat)
			if store[cat] and not done[cat] then
				done[cat] = true
				for _, ln in ipairs(section(prefix .. cat, store[cat], counts[cat] or #store[cat])) do
					out[#out + 1] = ln
				end
			end
		end
		for _, cat in ipairs(ITEM_ORDER) do emit(cat) end
		for cat in pairs(store) do emit(cat) end
		return out
	end

	local files = {}
	files["03_interactables.txt"] = join(
		section("PROXIMITY PROMPTS flagged [*keyword] (ATM/shop/bank/food/medicine/weapon/seed/...)", lists.prompts_flag, #lists.prompts_flag),
		section("PROXIMITY PROMPTS other", lists.prompts, totals.prompts - #lists.prompts_flag),
		section("CLICKDETECTORS flagged", lists.clicks_flag, #lists.clicks_flag),
		section("CLICKDETECTORS other", lists.clicks, totals.clicks - #lists.clicks_flag))
	files["04_vehicles_npcs.txt"] = join(
		section("SEATS / VEHICLESEATS", lists.seats, totals.seats),
		section("NPC HUMANOIDS (not players) with name category", lists.npcs, totals.npcs))
	files["05_remotes_values.txt"] = join(
		section("REMOTES (names only, never called by this script)", lists.remotes, totals.remotes),
		section("VALUE OBJECTS (Int/Number/String/Bool...)", lists.values, totals.values),
		section("BILLBOARDGUIS (overhead name/health bars)", lists.billboards, totals.billboards))
	files["11_items_catalog.txt"] = join(
		catSections(toolsByCat, toolCounts, "TOOLS you can hold, category: "),
		catSections(contByCat, contCounts, "MODELS/FOLDERS named like category: "))
	files["13_zones_spawns.txt"] = join(
		section("ZONES (safe/region/barrier/portal/... named objects and forcefields)", lists.zones, totals.zones))

	local extra = {}
	extra.stats = join(section("STAT-LIKE VALUE OBJECTS anywhere in the game (stamina/energy/hunger/hp/...)", lists.stats, totals.stats))
	extra.mobs = join(
		section("BOSS / MONSTER named models", lists.mobs, totals.mobs),
		section("SPAWN LOCATIONS and spawn-named objects", lists.spawns, totals.spawns))
	extra.classes = join(section("MODELS/FOLDERS named like class/job/role", contByCat["class"] or {}, contCounts["class"] or 0))

	local hist = {}
	for cn, n in pairs(classCount) do hist[#hist + 1] = { cn, n } end
	table.sort(hist, function(a, b) return a[2] > b[2] end)
	local H = { "== Workspace class histogram ==" }
	for i, e in ipairs(hist) do
		if i > 40 then break end
		H[#H + 1] = e[1] .. " : " .. e[2]
	end

	local meta = { truncated = truncated, totals = totals, toolCounts = toolCounts, contCounts = contCounts }
	return files, H, extra, meta
end

------------------------------------------------------------------ ภาพรวมแมพ: ตั้งค่าเกม + พื้นที่หลัก
local function scanOverview()
	local L = {}
	local function add(s) L[#L + 1] = s end
	local W = game:GetService("Workspace")
	add("== Workspace / game settings ==")
	add("StreamingEnabled=" .. tostring(W.StreamingEnabled) ..
		" (true = parts far from you are NOT loaded on your client; walk around while scanning)")
	add("Gravity=" .. tostring(W.Gravity) .. " FallenPartsDestroyHeight=" .. tostring(W.FallenPartsDestroyHeight))
	pcall(function()
		add("Players.RespawnTime=" .. tostring(Players.RespawnTime) .. " CharacterAutoLoads=" .. tostring(Players.CharacterAutoLoads))
	end)
	pcall(function()
		local Lt = game:GetService("Lighting")
		add("Lighting ClockTime=" .. tostring(Lt.ClockTime) .. " FogEnd=" .. tostring(Lt.FogEnd))
	end)
	add("PlaceVersion=" .. tostring(game.PlaceVersion))
	add("Workspace attrs: " .. attrs(W))
	add("ReplicatedStorage attrs: " .. attrs(RS))
	add("Players attrs: " .. attrs(Players))
	add("")
	add("== Top-level objects in Workspace (name, class, position, children) ==")
	local n = 0
	for _, c in ipairs(W:GetChildren()) do
		if c.ClassName ~= "Terrain" and c.ClassName ~= "Camera" then
			n = n + 1
			if n > 150 then
				add("... more")
				break
			end
			local pos = nil
			if c:IsA("Model") or c:IsA("BasePart") then pos = posOf(c) end
			add(c.Name .. " [" .. c.ClassName .. "] Pos=" .. p3(pos) .. " children=" .. #c:GetChildren())
		end
	end
	return table.concat(L, "\n")
end

------------------------------------------------------------------ คลาส + โมดูลข้อมูลของเกม
local function scanClassesAndData(deadline, shared, classText)
	local L = {}
	local function add(s) L[#L + 1] = s end
	add("== Teams ==")
	local okT, teams = pcall(function() return game:GetService("Teams"):GetTeams() end)
	if okT and #teams > 0 then
		for _, t in ipairs(teams) do
			add(string.format("%s color=%s AutoAssignable=%s players=%d attrs{%s}",
				t.Name, tostring(t.TeamColor), tostring(t.AutoAssignable), #t:GetPlayers(), attrs(t)))
		end
	else
		add("(no teams)")
	end
	add("")
	if classText and classText ~= "" then
		add(classText)
		add("")
	end
	add("== Game data modules read with require (names like item/food/med/weapon/class/stat/loot/shop/boss/mob/...) ==")
	if not CFG.READ_DATA_MODULES then
		add("(disabled: CFG.READ_DATA_MODULES = false)")
	elseif not shared.mods or #shared.mods == 0 then
		add("(no matching ModuleScripts found)")
	else
		for _, m in ipairs(shared.mods) do
			if os.clock() > deadline or #L > 6000 then
				add("(stopped by time/size limit)")
				break
			end
			add("-- " .. m:GetFullName())
			local ok, res = safeRequire(m)
			if not ok then
				add("   require failed: " .. tostring(res))
			else
				local out, budget = {}, { n = 0, max = 400 }
				dumpValue(res, "return", 0, out, budget, {})
				for _, ln in ipairs(out) do add(ln) end
				if budget.n >= budget.max then add("   (truncated at " .. budget.max .. " lines)") end
			end
			add("")
		end
	end
	return table.concat(L, "\n")
end

------------------------------------------------------------------ สแกน: GUI (หลอดเลือด/เงิน/HUD)
local function scanGui(deadline)
	local pg = lp:FindFirstChildOfClass("PlayerGui")
	if not pg then return "no PlayerGui" end
	local L = {}
	local function add(s) L[#L + 1] = s end
	add("== PlayerGui top-level ==")
	for _, g in ipairs(pg:GetChildren()) do
		local en = "-"
		if g:IsA("ScreenGui") then en = tostring(g.Enabled) end
		add(g.Name .. " [" .. g.ClassName .. "] Enabled=" .. en .. " descendants=" .. #g:GetDescendants())
	end
	add("")
	add("== Elements named like health/hp/blood/stamina/armor/money/cash/bar/ammo ==")
	local KW = { "health", "hp", "blood", "stamina", "armor", "armour", "energy", "money", "cash", "bar", "downed", "ammo" }
	local desc = pg:GetDescendants()
	local n = 0
	for i, d in ipairs(desc) do
		if i % 1500 == 0 then task.wait() end
		if os.clock() > deadline then
			add("(truncated by time)")
			break
		end
		if d:IsA("GuiObject") and n < 200 then
			local l = string.lower(d.Name)
			for _, k in ipairs(KW) do
				if string.find(l, k, 1, true) then
					local txt = ""
					if d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox") then
						txt = " Text=" .. string.format("%q", string.sub(d.Text, 1, 60))
					end
					add(d:GetFullName() .. " [" .. d.ClassName .. "] Visible=" .. tostring(d.Visible) .. " Size=" .. tostring(d.Size) .. txt)
					n = n + 1
					break
				end
			end
		end
	end
	add("")
	add("== Visible text on screen (HUD) ==")
	local m = 0
	for _, d in ipairs(desc) do
		if m >= 120 or os.clock() > deadline then break end
		if d:IsA("TextLabel") and d.Visible and d.Text ~= "" then
			add(d:GetFullName() .. " = " .. string.format("%q", string.sub(d.Text, 1, 80)))
			m = m + 1
		end
	end
	return table.concat(L, "\n")
end

------------------------------------------------------------------ สแกน: ปืน/สคริปที่เกี่ยวข้อง
local SCRIPT_KW = { "Raycast", "FindPartOnRay", "Mouse.Hit", "Mouse.Target", ".Hit", "ScreenPointToRay",
	"ViewportPointToRay", "GetMouseLocation", "FireServer", "InvokeServer", "LookVector", "Damage" }

local function keywordLines(scriptInst, maxLines)
	if not decompile then return nil, "decompile unavailable" end
	local ok, src = pcall(decompile, scriptInst)
	if not ok or type(src) ~= "string" then return nil, "decompile failed" end
	local res = {}
	for line in string.gmatch(src, "[^\r\n]+") do
		for _, kw in ipairs(SCRIPT_KW) do
			if string.find(line, kw, 1, true) then
				res[#res + 1] = string.sub((string.gsub(line, "^%s+", "")), 1, 140)
				break
			end
		end
		if #res >= maxLines then break end
	end
	return res
end

local function scanTools(deadline)
	local L = {}
	local function add(s) L[#L + 1] = s end
	local tools, seenT = {}, {}
	local function addTool(t)
		if not seenT[t] and #tools < 6 then
			seenT[t] = true
			tools[#tools + 1] = t
		end
	end
	local ch = lp.Character
	if ch then
		for _, c in ipairs(ch:GetChildren()) do
			if c:IsA("Tool") then addTool(c) end
		end
	end
	local bp = lp:FindFirstChildOfClass("Backpack")
	if bp then
		for _, c in ipairs(bp:GetChildren()) do
			if c:IsA("Tool") then addTool(c) end
		end
	end
	if #tools == 0 then add("No tool held or in Backpack. Hold the gun next time you run this.") end

	local scripts, seenS = {}, {}
	local function addScript(s)
		if not seenS[s] and #scripts < 40 then
			seenS[s] = true
			scripts[#scripts + 1] = s
		end
	end

	for _, t in ipairs(tools) do
		add("== Tool: " .. t:GetFullName() .. " ==")
		add("Attrs: " .. attrs(t))
		local n = 0
		for _, d in ipairs(t:GetDescendants()) do
			n = n + 1
			if n <= 60 then
				local a = attrs(d)
				add("  " .. d:GetFullName() .. " [" .. d.ClassName .. "]" .. (a ~= "" and (" attrs{" .. a .. "}") or ""))
			end
			if d:IsA("LocalScript") or d:IsA("ModuleScript") then addScript(d) end
		end
		if n > 60 then add("  ... +" .. (n - 60) .. " more") end
		add("")
	end

	pcall(function()
		for _, d in ipairs(RS:GetDescendants()) do
			if d:IsA("ModuleScript") then
				local nm = string.lower(d.Name)
				if string.find(nm, "gun", 1, true) or string.find(nm, "weapon", 1, true) or string.find(nm, "shoot", 1, true)
					or string.find(nm, "fire", 1, true) or string.find(nm, "bullet", 1, true) then
					addScript(d)
				end
			end
		end
	end)
	pcall(function()
		local ps = lp:FindFirstChild("PlayerScripts")
		if ps then
			for _, d in ipairs(ps:GetDescendants()) do
				if d:IsA("LocalScript") then addScript(d) end
			end
		end
	end)

	add("== Script keyword lines (decompiled; aim/raycast/remote/damage) ==")
	for _, s in ipairs(scripts) do
		if os.clock() > deadline or not alive() then
			add("(stopped by time limit)")
			break
		end
		local lines, why = keywordLines(s, 12)
		if lines == nil then
			add("[" .. s:GetFullName() .. "] " .. tostring(why))
			if why == "decompile unavailable" then break end
		elseif #lines > 0 then
			add("--- " .. s:GetFullName() .. " [" .. s.ClassName .. "]")
			for _, ln in ipairs(lines) do add("    " .. ln) end
		end
		task.wait()
	end
	return table.concat(L, "\n")
end

------------------------------------------------------------------ hook จดบันทึกการยิง (ไม่แก้ผลลัพธ์)
local WATCH = { Raycast = true, FindPartOnRay = true, FindPartOnRayWithIgnoreList = true,
	FindPartOnRayWithWhitelist = true, FireServer = true, InvokeServer = true, ScreenPointToRay = true,
	ViewportPointToRay = true, GetMouseLocation = true }

local GL = genv.__MCP_GUNLOG
if not GL then
	GL = { active = false, list = {}, counts = {}, t0 = os.clock() }
	genv.__MCP_GUNLOG = GL
end

local function hv(v)
	local t = typeof(v)
	if t == "Instance" then return "Instance:" .. tostring(v) end
	if t == "string" then return '"' .. string.sub(v, 1, 40) .. '"' end
	if t == "number" or t == "boolean" or t == "nil" then return tostring(v) end
	if t == "Vector3" or t == "Vector2" or t == "CFrame" then return t .. "(" .. tostring(v) .. ")" end
	return t
end

local hookReason = "not installed"
local function installHook()
	if not CFG.LOG_GUN_CALLS then
		hookReason = "disabled in CFG.LOG_GUN_CALLS"
		return
	end
	if genv.__MCP_HOOKED then
		hookReason = "installed"
		return
	end
	if not (hookmetamethod and newcclosure and checkcaller and getnamecallmethod) then
		hookReason = "executor lacks hookmetamethod/newcclosure/checkcaller/getnamecallmethod"
		return
	end
	local ok, err = pcall(function()
		local old
		old = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
			local m = getnamecallmethod()
			if GL.active and WATCH[m] and not checkcaller() then
				local a = table.pack(...)
				pcall(function()
					GL.counts[m] = (GL.counts[m] or 0) + 1
					if #GL.list < 250 then
						local parts = {}
						for i = 1, math.min(a.n, 6) do parts[i] = hv(a[i]) end
						GL.list[#GL.list + 1] = string.format("[%.1f] %s:%s(%s)", os.clock() - GL.t0, hv(self), m, table.concat(parts, ", "))
					end
				end)
			end
			return old(self, ...)
		end))
	end)
	if ok then
		genv.__MCP_HOOKED = true
		hookReason = "installed"
	else
		hookReason = "install failed: " .. tostring(err)
	end
end

------------------------------------------------------------------ สังเกตการเคลื่อนไหว/เลือด/ตาย/รถ/สเตมีนา/มอนสเตอร์ ตลอดช่วงสแกน
local STAT_NUMVAL = { IntValue = true, NumberValue = true, BoolValue = true }

local function observe(D0, obsEnd, shared)
	local events, stats, trace, snaps, npcSnaps, conns = {}, {}, {}, {}, {}, {}
	local srcs = {}
	local function ev(s)
		if #events < 400 then events[#events + 1] = string.format("[%5.1f] %s", os.clock() - D0, s) end
	end
	local function hookChar(p, ch, initial)
		if not initial then ev(p.Name .. " character added (spawn/respawn)") end
		task.spawn(function()
			local hum = ch:WaitForChild("Humanoid", 5)
			if hum then
				conns[#conns + 1] = hum.Died:Connect(function()
					local hrp = ch:FindFirstChild("HumanoidRootPart")
					ev(p.Name .. " DIED pos=" .. p3(hrp and hrp.Position))
				end)
			end
		end)
		if p == lp then
			conns[#conns + 1] = ch.ChildAdded:Connect(function(c)
				if c:IsA("Tool") then ev("ME equipped tool: " .. c.Name) end
			end)
			conns[#conns + 1] = ch.ChildRemoved:Connect(function(c)
				if c:IsA("Tool") then ev("ME unequipped tool: " .. c.Name) end
			end)
		end
	end
	local function hookPlayer(p)
		conns[#conns + 1] = p.CharacterAdded:Connect(function(ch) hookChar(p, ch, false) end)
		if p.Character then hookChar(p, p.Character, true) end
	end
	for _, p in ipairs(Players:GetPlayers()) do hookPlayer(p) end
	conns[#conns + 1] = Players.PlayerAdded:Connect(function(p)
		ev(p.Name .. " joined")
		hookPlayer(p)
	end)
	conns[#conns + 1] = Players.PlayerRemoving:Connect(function(p) ev(p.Name .. " left") end)

	-- รวบรวมค่าของตัวเองที่น่าจะเป็นสเตมีนา/ความหิว/เลือด ฯลฯ แล้วจับตาดูว่าเปลี่ยนตอนไหน
	local function addSrc(label, getter)
		if #srcs < 90 then srcs[#srcs + 1] = { label = label, get = getter, changes = 0, evs = {} } end
	end
	local function attrSources(inst, tag)
		local okA, t = pcall(function() return inst:GetAttributes() end)
		if okA and type(t) == "table" then
			for k, v in pairs(t) do
				local tv = typeof(v)
				if tv == "number" or tv == "boolean" then
					addSrc(tag .. ".attr." .. tostring(k), function() return inst:GetAttribute(k) end)
				end
			end
		end
	end
	pcall(function()
		attrSources(lp, "Player")
		local ch = lp.Character
		if ch then
			attrSources(ch, "Character")
			local hum = ch:FindFirstChildOfClass("Humanoid")
			if hum then
				attrSources(hum, "Humanoid")
				addSrc("Humanoid.WalkSpeed", function() return hum.WalkSpeed end)
				addSrc("Humanoid.JumpPower", function() return hum.JumpPower end)
				addSrc("Humanoid.Health", function() return hum.Health end)
				addSrc("Humanoid.MaxHealth", function() return hum.MaxHealth end)
			end
			for _, d in ipairs(ch:GetDescendants()) do
				if STAT_NUMVAL[d.ClassName] then addSrc(d:GetFullName(), function() return d.Value end) end
			end
		end
		for _, c in ipairs(lp:GetChildren()) do
			if c.Name ~= "PlayerGui" and c.Name ~= "PlayerScripts" then
				if STAT_NUMVAL[c.ClassName] then addSrc(c:GetFullName(), function() return c.Value end) end
				for _, d in ipairs(c:GetDescendants()) do
					if STAT_NUMVAL[d.ClassName] then addSrc(d:GetFullName(), function() return d.Value end) end
				end
			end
		end
		local pg = lp:FindFirstChildOfClass("PlayerGui")
		if pg then
			local g0, gn = os.clock(), 0
			for i, d in ipairs(pg:GetDescendants()) do
				if i % 1500 == 0 then task.wait() end
				if os.clock() - g0 > 8 or gn >= 20 then break end
				if cachedMatch(statCache, STAT_KW, d.Name) and d:IsA("GuiObject") then
					gn = gn + 1
					addSrc(d:GetFullName() .. ".SizeX", function() return d.Size.X.Scale + d.Size.X.Offset / 1000 end)
					if d:IsA("TextLabel") then
						addSrc(d:GetFullName() .. ".TextNumber", function() return tonumber(string.match(d.Text, "%-?%d+%.?%d*")) end)
					end
				end
			end
		end
	end)

	GL.list, GL.counts, GL.t0, GL.active = {}, {}, os.clock(), true

	local lastTrace, lastSnap, lastNpc = -10, -100, -100
	while os.clock() < obsEnd and alive() do
		local now = os.clock() - D0
		for _, p in ipairs(Players:GetPlayers()) do
			local ch = p.Character
			local hum = ch and ch:FindFirstChildOfClass("Humanoid")
			local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
			if hum and hrp then
				local st = stats[p.Name]
				if not st then
					st = { maxSpeed = 0, lastHp = hum.Health, minHp = hum.Health, maxHp = hum.MaxHealth,
						vehSpeed = 0, seat = nil, samples = 0, lastWs = hum.WalkSpeed }
					stats[p.Name] = st
				end
				st.samples = st.samples + 1
				local spd = hrp.AssemblyLinearVelocity.Magnitude
				if spd > st.maxSpeed then st.maxSpeed = spd end
				local hp = hum.Health
				if hp ~= st.lastHp then
					ev(string.format("%s health %.1f -> %.1f (max %.1f) pos=%s", p.Name, st.lastHp, hp, hum.MaxHealth, p3(hrp.Position)))
					st.lastHp = hp
				end
				if hp < st.minHp then st.minHp = hp end
				if hum.MaxHealth > st.maxHp then st.maxHp = hum.MaxHealth end
				if p == lp and hum.WalkSpeed ~= st.lastWs then
					ev(string.format("ME WalkSpeed %.1f -> %.1f (sprint/slow?)", st.lastWs, hum.WalkSpeed))
					st.lastWs = hum.WalkSpeed
				end
				local seat = hum.SeatPart
				local seatName = seat and seat:GetFullName() or nil
				if seatName ~= st.seat then
					ev(p.Name .. " seat: " .. tostring(st.seat) .. " -> " .. tostring(seatName))
					st.seat = seatName
				end
				if seat then
					local vs = seat.AssemblyLinearVelocity.Magnitude
					if vs > st.vehSpeed then st.vehSpeed = vs end
				end
				if p == lp and now - lastTrace >= 1 and #trace < 130 then
					lastTrace = now
					local tool = ch:FindFirstChildOfClass("Tool")
					trace[#trace + 1] = string.format("[%5.1f] pos=%s speed=%.1f hp=%.1f tool=%s seat=%s",
						now, p3(hrp.Position), spd, hp, tool and tool.Name or "-", seatName or "-")
				end
			end
		end

		for _, s in ipairs(srcs) do
			local okS, val = pcall(s.get)
			if okS then
				if type(val) == "boolean" then val = val and 1 or 0 end
				if type(val) == "number" then
					if s.first == nil then
						s.first, s.min, s.max, s.last = val, val, val, val
					else
						if val ~= s.last then
							s.changes = s.changes + 1
							if #s.evs < 4 then
								s.evs[#s.evs + 1] = string.format("[%5.1f] %s -> %s", now, tostring(s.last), tostring(val))
							end
							s.last = val
						end
						if val < s.min then s.min = val end
						if val > s.max then s.max = val end
					end
				end
			end
		end

		if now - lastSnap >= 10 then
			lastSnap = now
			local parts = {}
			for _, p in ipairs(Players:GetPlayers()) do
				local hrp = p.Character and p.Character:FindFirstChild("HumanoidRootPart")
				if hrp then parts[#parts + 1] = p.Name .. "=" .. p3(hrp.Position) end
			end
			if #snaps < 14 then snaps[#snaps + 1] = string.format("[%5.1f] %s", now, table.concat(parts, "  ")) end
		end

		if shared.npcs and now - lastNpc >= 5 and #npcSnaps < 18 then
			lastNpc = now
			local myHrp = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
			if myHrp then
				local arr = {}
				for _, h in ipairs(shared.npcs) do
					local ch = h.Parent
					if ch then
						local root = ch:FindFirstChild("HumanoidRootPart") or ch.PrimaryPart
						if root then
							arr[#arr + 1] = { dist = (root.Position - myHrp.Position).Magnitude, h = h, ch = ch }
						end
					end
				end
				table.sort(arr, function(a, b) return a.dist < b.dist end)
				local parts = {}
				for i = 1, math.min(#arr, CFG.NPC_SAMPLES) do
					local e = arr[i]
					parts[#parts + 1] = string.format("%s hp=%.0f/%.0f d=%.0f", e.ch.Name, e.h.Health, e.h.MaxHealth, e.dist)
				end
				npcSnaps[#npcSnaps + 1] = string.format("[%5.1f] %d NPCs known, nearest: %s", now, #arr, table.concat(parts, " | "))
			end
		end

		task.wait(CFG.OBSERVE_INTERVAL)
	end

	GL.active = false
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end

	local L = {}
	local function add(s) L[#L + 1] = s end
	add("== Per-player stats over the observation window ==")
	local names = {}
	for n in pairs(stats) do names[#names + 1] = n end
	table.sort(names)
	for _, n in ipairs(names) do
		local s = stats[n]
		add(string.format("%s: samples=%d maxSpeed=%.1f HP min=%.1f max=%.1f vehicleMaxSpeed=%.1f", n, s.samples, s.maxSpeed, s.minHp, s.maxHp, s.vehSpeed))
	end
	add("")
	add("== Events (health changes, deaths, seats, tools, WalkSpeed, join/leave) ==")
	for _, e in ipairs(events) do add(e) end
	add("")
	add("== Position snapshots every 10s ==")
	for _, s in ipairs(snaps) do add(s) end
	add("")
	add("== Local player trace (1/s) ==")
	for _, s in ipairs(trace) do add(s) end
	add("")
	add("== Gun/aim call log (hook status: " .. hookReason .. ") ==")
	for m, c in pairs(GL.counts) do add("count " .. m .. " = " .. c) end
	for _, s in ipairs(GL.list) do add(s) end

	local S = {}
	table.sort(srcs, function(a, b) return a.changes > b.changes end)
	S[#S + 1] = "== Your own values that CHANGED during the scan (stamina/hunger/etc. show here if you sprinted, ate or got hit) =="
	local changed = 0
	local still = {}
	for _, s in ipairs(srcs) do
		if s.changes > 0 then
			changed = changed + 1
			S[#S + 1] = string.format("%s: first=%s last=%s min=%s max=%s changes=%d  e.g. %s",
				s.label, tostring(s.first), tostring(s.last), tostring(s.min), tostring(s.max), s.changes,
				table.concat(s.evs, " ; "))
		else
			still[#still + 1] = s.label .. "=" .. tostring(s.first)
		end
	end
	if changed == 0 then S[#S + 1] = "(nothing changed: sprint, eat/drink, take damage or use items while scanning)" end
	S[#S + 1] = ""
	S[#S + 1] = "== Values that did NOT change (" .. #still .. ") =="
	for i, s in ipairs(still) do
		if i > 80 then
			S[#S + 1] = "..."
			break
		end
		S[#S + 1] = s
	end

	local Nl = { "== Nearest NPC/monster snapshots every 5s (hp dropping = damage dealt; d = distance) ==" }
	for _, s in ipairs(npcSnaps) do Nl[#Nl + 1] = s end
	if #npcSnaps == 0 then Nl[#Nl + 1] = "(no NPC snapshot: no NPC humanoids found, or the map scan finished too late)" end

	return table.concat(L, "\n"), table.concat(S, "\n"), table.concat(Nl, "\n")
end

------------------------------------------------------------------ เซฟไฟล์ + ส่งขึ้นเซิร์ฟเวอร์
local function uploadFile(folder, name, content)
	if not BASE then return end
	local n = math.max(1, math.ceil(#content / CFG.UPLOAD_CHUNK))
	for i = 1, n do
		local piece = string.sub(content, (i - 1) * CFG.UPLOAD_CHUNK + 1, i * CFG.UPLOAD_CHUNK)
		local body = jenc({ folder = folder, name = name, content = piece, part = i })
		if not body then
			log("upload encode failed: " .. name)
			return
		end
		local _, err = http("POST", "/dump", body)
		if err then
			log("upload " .. name .. " failed: " .. tostring(err))
			return
		end
	end
end

local dumping = false
local lastFolder = nil

local function runDump(upload)
	if dumping then return false, "dump already running" end
	dumping = true
	local D0 = os.clock()
	local passEnd = D0 + CFG.PASS_SECONDS
	local staticEnd = D0 + CFG.STATIC_SECONDS
	local obsEnd = D0 + CFG.TOTAL_SECONDS - 10
	local folder = tostring(game.PlaceId) .. "_" .. os.date("%Y%m%d_%H%M%S")
	lastFolder = folder
	log("เริ่มสแกน/ดัม " .. CFG.TOTAL_SECONDS .. " วินาที -> " .. CFG.FOLDER .. "/" .. folder)
	notify("MCP", "เริ่มสแกนแมพ " .. CFG.TOTAL_SECONDS .. " วินาที (วิ่ง/กิน/สู้ไปด้วยเพื่อเก็บข้อมูล)", 6)
	if upload and BASE then
		local s = jenc({ state = "running", folder = folder, note = "started" })
		if s then http("POST", "/dumpstate", s) end
	end

	local files, errors = {}, {}
	local function section(name, fn)
		local ok, res = pcall(fn)
		if ok and type(res) == "string" then
			files[name] = res
		else
			files[name] = "ERROR: " .. tostring(res)
			errors[#errors + 1] = name
		end
	end

	installHook()
	local shared = { npcs = nil, mods = nil }
	local obsResult, statResult, npcResult, obsDone = nil, nil, nil, false
	task.spawn(function()
		local ok, a, b, c = pcall(observe, D0, obsEnd, shared)
		if ok then
			obsResult, statResult, npcResult = a, b, c
		else
			obsResult = "ERROR: " .. tostring(a)
		end
		obsDone = true
	end)

	section("01_players.txt", scanPlayers)

	local hist, extra, meta = nil, {}, nil
	local okPass, passFiles, passHist, passExtra, passMeta = pcall(scanPass, passEnd, shared)
	if okPass and type(passFiles) == "table" then
		for k, v in pairs(passFiles) do files[k] = v end
		hist, extra, meta = passHist, passExtra or {}, passMeta
	else
		files["03_interactables.txt"] = "ERROR: " .. tostring(passFiles)
		errors[#errors + 1] = "scanPass"
	end

	section("02_workspace_tree.txt", function()
		local L = treeLines(game:GetService("Workspace"), 4, CFG.MAX_TREE_LINES)
		local out = { "== Workspace tree (depth 4, children capped per level) ==" }
		for _, s in ipairs(L) do out[#out + 1] = s end
		out[#out + 1] = ""
		if hist then
			for _, s in ipairs(hist) do out[#out + 1] = s end
		end
		out[#out + 1] = ""
		out[#out + 1] = "== ReplicatedStorage tree (depth 3) =="
		for _, s in ipairs(treeLines(RS, 3, 400)) do out[#out + 1] = s end
		return table.concat(out, "\n")
	end)
	section("06_gui.txt", function() return scanGui(staticEnd) end)
	section("07_tools_and_scripts.txt", function() return scanTools(staticEnd) end)
	section("12_classes_and_data.txt", function() return scanClassesAndData(staticEnd, shared, extra.classes) end)
	section("13_zones_spawns.txt", function()
		return scanOverview() .. "\n\n" .. (files["13_zones_spawns.txt"] or "")
	end)

	while not obsDone and os.clock() < obsEnd + 8 and alive() do task.wait(0.25) end
	files["08_observation.txt"] = obsResult or "observation did not finish in time"
	files["09_stats_stamina.txt"] = (extra.stats or "") .. "\n\n" .. (statResult or "(no observed stats)")
	files["10_mobs_bosses.txt"] = (extra.mobs or "") .. "\n\n" .. (npcResult or "(no NPC snapshots)")

	local sum = {}
	sum[#sum + 1] = "MCP Bridge v0 dump summary"
	sum[#sum + 1] = "time: " .. os.date("%Y-%m-%d %H:%M:%S")
	sum[#sum + 1] = "executor: " .. execName()
	sum[#sum + 1] = "PlaceId=" .. game.PlaceId .. " GameId=" .. game.GameId .. " JobId=" .. game.JobId
	sum[#sum + 1] = "player: " .. lp.Name .. " (" .. lp.UserId .. ")"
	sum[#sum + 1] = "StreamingEnabled=" .. tostring(game:GetService("Workspace").StreamingEnabled)
	sum[#sum + 1] = string.format("duration: %.1fs of %ds budget", os.clock() - D0, CFG.TOTAL_SECONDS)
	sum[#sum + 1] = "hook: " .. hookReason
	sum[#sum + 1] = "errors in sections: " .. (#errors > 0 and table.concat(errors, ", ") or "none")
	if meta then
		sum[#sum + 1] = "map pass truncated by time: " .. tostring(meta.truncated)
		local t = meta.totals
		sum[#sum + 1] = string.format("found: prompts=%d clicks=%d seats=%d npcs=%d remotes=%d values=%d stats=%d mobs=%d zones=%d spawns=%d",
			t.prompts, t.clicks, t.seats, t.npcs, t.remotes, t.values, t.stats, t.mobs, t.zones, t.spawns)
		local tc = {}
		for k, v in pairs(meta.toolCounts) do tc[#tc + 1] = k .. "=" .. v end
		table.sort(tc)
		sum[#sum + 1] = "tools by category: " .. (#tc > 0 and table.concat(tc, ", ") or "none")
		local cc = {}
		for k, v in pairs(meta.contCounts) do cc[#cc + 1] = k .. "=" .. v end
		table.sort(cc)
		sum[#sum + 1] = "models/folders by category: " .. (#cc > 0 and table.concat(cc, ", ") or "none")
	end
	sum[#sum + 1] = "capabilities:"
	local caps = capabilities()
	local capNames = {}
	for k in pairs(caps) do capNames[#capNames + 1] = k end
	table.sort(capNames)
	for _, k in ipairs(capNames) do sum[#sum + 1] = "  " .. k .. " = " .. tostring(caps[k]) end
	sum[#sum + 1] = "files:"
	for k, v in pairs(files) do sum[#sum + 1] = "  " .. k .. " (" .. #v .. " chars)" end
	files["00_summary.txt"] = table.concat(sum, "\n")

	-- เซฟลงโฟลเดอร์ของ executor
	local usable = false
	pcall(function()
		if writefile and makefolder and isfolder then
			if not isfolder(CFG.FOLDER) then makefolder(CFG.FOLDER) end
			if not isfolder(CFG.FOLDER .. "/" .. folder) then makefolder(CFG.FOLDER .. "/" .. folder) end
			usable = true
		end
	end)
	local saved = 0
	local names = {}
	for k in pairs(files) do names[#names + 1] = k end
	table.sort(names)
	for _, name in ipairs(names) do
		local path = usable and (CFG.FOLDER .. "/" .. folder .. "/" .. name) or ("MCP_" .. folder .. "_" .. name)
		local ok = pcall(function() writefile(path, files[name]) end)
		if ok then saved = saved + 1 else log("writefile failed: " .. path) end
		if upload then uploadFile(folder, name, files[name]) end
	end
	if upload and BASE then
		local s = jenc({ state = "done", folder = folder, note = saved .. " files saved" })
		if s then http("POST", "/dumpstate", s) end
	end
	dumping = false
	log("สแกนเสร็จ บันทึก " .. saved .. " ไฟล์ -> " .. (usable and (CFG.FOLDER .. "/" .. folder) or "workspace (ไม่มี makefolder)"))
	notify("MCP", "สแกนเสร็จ บันทึก " .. saved .. " ไฟล์ที่ " .. CFG.FOLDER .. "/" .. folder, 8)
	return true
end

------------------------------------------------------------------ รับคำสั่งจาก AI
local function reply(id, ok, output)
	local s = jenc({ id = id, ok = ok, output = output })
	if s then http("POST", "/result", s) end
end

local function handleCmd(cmd)
	local ok, out = pcall(function()
		if cmd.type == "exec" then
			return execLua(cmd.code)
		elseif cmd.type == "dump" then
			if dumping then return "dump already running" end
			task.spawn(runDump, true)
			return "dump started (about " .. CFG.TOTAL_SECONDS .. "s). Poll roblox_status, then roblox_list_dumps."
		elseif cmd.type == "decompile" then
			if not decompile then return "decompile unavailable in this executor" end
			local inst, err = resolvePath(tostring(cmd.path or ""))
			if not inst then return "ERROR: " .. tostring(err) end
			local okD, src = pcall(decompile, inst)
			if not okD then return "decompile error: " .. tostring(src) end
			src = tostring(src)
			if #src > 150000 then src = string.sub(src, 1, 150000) .. "\n...(truncated)" end
			return src
		elseif cmd.type == "tree" then
			local inst, err = resolvePath(tostring(cmd.path or "Workspace"))
			if not inst then return "ERROR: " .. tostring(err) end
			return table.concat(treeLines(inst, tonumber(cmd.depth) or 3, 1500), "\n")
		end
		return "unknown command type: " .. tostring(cmd.type)
	end)
	reply(cmd.id, ok, tostring(out))
end

local function pollLoop()
	local fails = 0
	while alive() do
		local body = http("GET", "/poll")
		if body then
			fails = 0
			local okJ, cmd = pcall(function() return HttpService:JSONDecode(body) end)
			if okJ and type(cmd) == "table" and cmd.id then
				task.spawn(handleCmd, cmd)
			end
		else
			fails = fails + 1
			if fails >= 15 then
				log("การเชื่อมต่อหลุด หยุดรับคำสั่ง")
				notify("MCP", "การเชื่อมต่อหลุด (รันสคริปใหม่เพื่อต่ออีกครั้ง)", 8)
				break
			end
		end
		task.wait(CFG.POLL_INTERVAL)
	end
end

------------------------------------------------------------------ เริ่มทำงาน
local function main()
	log("เริ่ม MCP Bridge v0 | executor: " .. execName())
	local connected = false
	if reqFn then
		local deadline = os.clock() + CFG.CONNECT_TIMEOUT
		while os.clock() < deadline and alive() do
			if tryConnect() then
				connected = true
				break
			end
			task.wait(2)
		end
	else
		log("executor นี้ไม่มีฟังก์ชัน request/http_request จึงต่อ MCP ไม่ได้")
	end
	if not alive() then return end

	if connected then
		hello()
		notify("MCP", "เชื่อมสำเร็จแล้ว", 6)
		task.spawn(pollLoop)
		task.spawn(runDump, true)
	else
		notify("MCP", "เชื่อมไม่สำเร็จ สแกนเก็บไฟล์ในเครื่องแทน", 8)
		if CFG.DUMP_IF_NOT_CONNECTED then task.spawn(runDump, false) end
	end
end

local okMain, errMain = pcall(main)
if not okMain then
	warn("[MCP] error: " .. tostring(errMain))
	notify("MCP", "สคริปมีข้อผิดพลาด ดู Console", 8)
end
