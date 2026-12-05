-- FarmHand Telemetry :: Realistic Livestock frame collector
-- Uses RealisticLivestockAPI exclusively. It publishes read-only livestock data.

FarmHandLivestockCollector = {}

local HUGE = math.huge

local function finite(v)
    return type(v) == "number" and v == v and v ~= HUGE and v ~= -HUGE
end

local function esc(s)
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\")
    s = s:gsub('"', '\\"')
    s = s:gsub("\n", " ")
    s = s:gsub("\r", "")
    s = s:gsub("%c", " ")
    return s
end

local function jstr(v)
    if type(v) ~= "string" or v == "" then return "null" end
    return '"' .. esc(v) .. '"'
end

local function jnum(v, fmt)
    if not finite(v) then return "null" end
    return string.format(fmt or "%.2f", v)
end

local function jint(v)
    if not finite(v) then return "null" end
    return tostring(math.floor(v + 0.5))
end

local function jbool(v)
    if type(v) ~= "boolean" then return "null" end
    return v and "true" or "false"
end

local function kv(k, v)
    return '"' .. k .. '":' .. v
end

local function obj(parts)
    return "{" .. table.concat(parts, ",") .. "}"
end

local function arr(parts)
    return "[" .. table.concat(parts, ",") .. "]"
end

local function call(fn, obj, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, obj, ...)
    if ok then return a, b, c, d end
    return nil
end

local function placeableName(placeable)
    local name = nil
    pcall(function()
        if type(placeable.getName) == "function" then name = placeable:getName()
        elseif type(placeable.getFullName) == "function" then name = placeable:getFullName() end
    end)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

local function placeablePosition(placeable)
    local x, z = nil, nil
    pcall(function()
        if type(placeable.getPosition) == "function" then
            x, _, z = placeable:getPosition()
        elseif placeable.rootNode ~= nil then
            x, _, z = getWorldTranslation(placeable.rootNode)
        end
    end)
    return x, z
end

local function placeableId(placeable)
    local id = nil
    pcall(function()
        if type(placeable.getUniqueId) == "function" then id = placeable:getUniqueId()
        elseif type(placeable.uniqueId) == "string" then id = placeable.uniqueId end
    end)
    return id
end

local function placeableOwner(placeable)
    local owner = nil
    pcall(function()
        if type(placeable.getOwnerFarmId) == "function" then owner = placeable:getOwnerFarmId() end
    end)
    if owner == nil then pcall(function() owner = placeable.ownerFarmId end) end
    if finite(owner) then return owner end
    return nil
end

local function animalCompositeId(info)
    if type(info) ~= "table" or type(info.id) ~= "table" then return nil end
    local id = info.id
    local parts = {}
    if type(id.type) == "string" then parts[#parts + 1] = id.type end
    if type(id.country) == "string" then parts[#parts + 1] = id.country end
    if type(id.herd) == "string" then parts[#parts + 1] = id.herd end
    if type(id.number) == "string" then parts[#parts + 1] = id.number end
    if #parts == 0 then return nil end
    return table.concat(parts, "/")
end

local logged = {}
local function logOnce(key, fmt, ...)
    if logged[key] then return end
    logged[key] = true
    local ok, msg = pcall(string.format, fmt, ...)
    print("[FarmHand] LIVESTOCK " .. (ok and msg or tostring(fmt)))
end

function FarmHandLivestockCollector.build(farmId)
    local RL = _G.RealisticLivestockAPI
    if type(RL) ~= "table" then RL = rawget(getfenv(0), "RealisticLivestockAPI") end
    if type(RL) ~= "table" then pcall(function() RL = RealisticLivestockAPI end) end

    if type(RL) ~= "table" then
        logOnce("missing-api", "API unavailable RealisticLivestockAPI=nil")
        return '{"event":"livestock","count":0,"animalpens":[]}'
    end

    if type(RL.isReady) ~= "function" or not RL:isReady() then
        logOnce("not-ready", "API is not ready")
        return '{"event":"livestock","count":0,"animalpens":[]}'
    end

    local pens = {}
    local placeables = nil
    pcall(function()
        local hs = g_currentMission.husbandrySystem
        if hs ~= nil and type(hs.getPlaceablesByFarm) == "function" then
            placeables = hs:getPlaceablesByFarm(farmId)
        end
    end)
    if type(placeables) ~= "table" then
        pcall(function()
            if g_currentMission.placeableSystem ~= nil then
                placeables = g_currentMission.placeableSystem.placeables
            end
        end)
    end

    local animalpenCount = 0
    local animalCount = 0
    local placeableCount = 0

    for _, placeable in pairs(placeables or {}) do
        placeableCount = placeableCount + 1
        local animals = nil
        pcall(function()
            local a, reason = RL.getAnimalsIn(placeable)
            if type(a) == "table" then
                animals = a
            else
                logOnce("animals-in-error", "getAnimalsIn pen=%s reason=%s", tostring(placeableName(placeable)), tostring(reason))
            end
        end)

        if type(animals) == "table" then
            animalpenCount = animalpenCount + 1
            local penParts = {
                kv("id", jstr(placeableId(placeable))),
                kv("name", jstr(placeableName(placeable))),
            }

            local px, pz = placeablePosition(placeable)
            penParts[#penParts + 1] = kv("x", jnum(px, "%.1f"))
            penParts[#penParts + 1] = kv("z", jnum(pz, "%.1f"))

            local items = {}
            for _, animal in ipairs(animals or {}) do
                local info = nil
                pcall(function() info = RL.describeAnimal(animal) end)
                if type(info) == "table" then
                    local value = nil
                    pcall(function() value = RL.getAnimalValue(animal) end)

                    local genetics = type(info.genetics) == "table" and info.genetics or {}
                    local id = animalCompositeId(info)
                    local animalParts = {
                        kv("id", jstr(id)),
                        kv("type", jstr(info.type)),
                        kv("subType", jstr(info.subType)),
                        kv("gender", jstr(info.gender)),
                        kv("age", jint(info.age)),
                        kv("name", jstr(info.name)),
                        kv("weight", jnum(info.weight, "%.2f")),
                        kv("targetWeight", jnum(info.targetWeight, "%.2f")),
                        kv("health", jnum(info.health, "%.1f")),
                        kv("pregnant", jbool(info.pregnant)),
                        kv("lactating", jbool(info.lactating)),
                        kv("castrated", jbool(info.castrated)),
                        kv("diseased", jbool(info.diseased)),
                        kv("value", jnum(value, "%.2f")),
                        kv("genetics", obj({
                            kv("health", jnum(genetics.health, "%.3f")),
                            kv("fertility", jnum(genetics.fertility, "%.3f")),
                            kv("metabolism", jnum(genetics.metabolism, "%.3f")),
                            kv("quality", jnum(genetics.quality, "%.3f")),
                            kv("productivity", jnum(genetics.productivity, "%.3f")),
                        })),
                    }

                    items[#items + 1] = obj(animalParts)
                    animalCount = animalCount + 1
                end
            end

            penParts[#penParts + 1] = kv("count", jint(#items))
            penParts[#penParts + 1] = kv("animals", arr(items))
            pens[#pens + 1] = obj(penParts)
        end
    end

    logOnce("frame-ready", "frame ready placeables=%d pens=%d animals=%d farmId=%s", placeableCount, animalpenCount, animalCount, tostring(farmId))
    return obj({
        kv("event", jstr("livestock")),
        kv("count", jint(animalCount)),
        kv("livestockcount", jint(animalCount)),
        kv("animalcount", jint(animalCount)),
        kv("animalpencount", jint(animalpenCount)),
        kv("animalpens", arr(pens)),
    })
end

function FarmHandLivestockCollector.frame(farmId)
    return FarmHandLivestockCollector.build(farmId)
end
