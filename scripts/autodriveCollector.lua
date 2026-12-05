-- FarmHand Telemetry :: AutoDrive frame collector
--
-- Widget-only frame for AutoDrive workers. Every read is guarded; if AutoDrive
-- is not present this emits an empty frame.

FarmHandAutodriveCollector = {}

local adLogged = {}
local function adLogOnce(key, fmt, ...)
    key = tostring(key)
    if adLogged[key] then return end
    adLogged[key] = true
    local ok, msg = pcall(string.format, fmt, ...)
    print("[FarmHand] AD " .. (ok and msg or tostring(fmt)))
end

local HUGE = math.huge
local function finite(v) return type(v) == "number" and v == v and v ~= HUGE and v ~= -HUGE end

local function esc(s)
    if FarmHandCollectors ~= nil and type(FarmHandCollectors.esc) == "function" then
        return FarmHandCollectors.esc(s)
    end
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\")
    s = s:gsub('"', '\\"')
    s = s:gsub("\n", "\\n")
    s = s:gsub("\r", "\\r")
    s = s:gsub("\t", "\\t")
    return s
end

local function jstr(s) if s == nil then return "null" end return '"' .. esc(s) .. '"' end
local function jbool(b) if b == nil then return "null" end return b == true and "true" or "false" end
local function jnum(v, fmt) if not finite(v) then return "null" end return string.format(fmt or "%.2f", v) end
local function jint(v) if not finite(v) then return "null" end return string.format("%d", math.floor(v + 0.5)) end
local function kv(k, v) return '"' .. k .. '":' .. v end
local function obj(parts) return "{" .. table.concat(parts, ",") .. "}" end
local function arr(parts) return "[" .. table.concat(parts, ",") .. "]" end

local function ownerOf(v)
    local id = nil
    pcall(function() id = v:getOwnerFarmId() end)
    if id == nil then pcall(function() id = v.ownerFarmId end) end
    return id
end

local function nodePosition(node)
    local x, z = nil, nil
    pcall(function()
        if node == nil then return end
        local wx, _, wz = getWorldTranslation(node)
        x, z = wx, wz
    end)
    return x, z
end

local function netId(v)
    local id = nil
    pcall(function() id = NetworkUtil.getObjectId(v) end)
    return id
end

local function controlledVehicle()
    local v = nil
    pcall(function() v = g_localPlayer ~= nil and g_localPlayer:getCurrentVehicle() or nil end)
    if v == nil then pcall(function() v = g_currentMission ~= nil and g_currentMission.controlledVehicle or nil end) end
    return v
end

local function adStateModule(v)
    local sm = nil
    pcall(function()
        sm = v.ad ~= nil and v.ad.stateModule or nil
        if sm == nil and v.spec_autodrive ~= nil then sm = v.spec_autodrive.stateModule or v.spec_autodrive end
        if sm == nil and v.spec_autoDrive ~= nil then sm = v.spec_autoDrive.stateModule or v.spec_autoDrive end
    end)
    if type(sm) ~= "table" then return nil end
    return sm
end

local function isAutoDriveActive(v)
    local active = false
    pcall(function()
        local sm = adStateModule(v)
        if sm ~= nil and type(sm.isActive) == "function" then active = sm:isActive() == true end
        if not active and type(v.getIsAIActive) == "function" then active = v:getIsAIActive() == true end
    end)
    return active
end

local function hasAutoDrive(v)
    if v == controlledVehicle() then
        if v.ad ~= nil or v.spec_autodrive ~= nil or v.spec_autoDrive ~= nil then return true end
    end
    return adStateModule(v) ~= nil
end

local function adRootSettings(sm)
    local p = {}
    local mode = nil
    pcall(function() if type(sm.getMode) == "function" then mode = sm:getMode() end end)

    local targetId = nil
    pcall(function()
        if targetId == nil and type(sm.getSecondMarkerId) == "function" then targetId = sm:getSecondMarkerId() end
        if targetId == nil and type(sm.getTargetId) == "function" then targetId = sm:getTargetId() end
        if targetId == nil and type(sm.getDestinationId) == "function" then targetId = sm:getDestinationId() end
        if targetId == nil and finite(sm.secondMarker) then targetId = sm.secondMarker end
        if targetId == nil and finite(sm.targetId) then targetId = sm.targetId end
    end)

    local targetName = nil
    pcall(function()
        if targetName == nil and type(sm.getTargetName) == "function" then targetName = sm:getTargetName() end
        if targetName == nil and type(sm.getDestinationName) == "function" then targetName = sm:getDestinationName() end
        if targetName == nil and type(sm.getSecondMarker) == "function" then targetName = sm:getSecondMarker() end
        if targetName == nil and type(sm.targetName) == "string" then targetName = sm.targetName end
    end)

    return mode, targetId, targetName
end

function FarmHandAutodriveCollector.targetsJson()
    local targets = {}
    local names = {}
    local seen = {}
    local sourcePath = nil
    pcall(function()
        local saveDir = g_currentMission ~= nil and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.savegameDirectory or nil
        if type(saveDir) == "string" and saveDir ~= "" then
            sourcePath = saveDir .. "/AutoDrive_config.xml"
        else
            local profile = nil
            pcall(function() profile = getUserProfileAppPath() end)
            local index = g_currentMission ~= nil and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.savegameIndex or nil
            if type(profile) == "string" and index ~= nil then
                sourcePath = profile .. "savegame" .. tostring(index) .. "/AutoDrive_config.xml"
            end
        end
    end)

    local function addTarget(id, name, x, z)
        local key = tostring(id or name or "")
        if key == "" or seen[key] then return end
        seen[key] = true
        names[#names + 1] = tostring(name or "")
        targets[#targets + 1] = obj({
            kv("id", jint(id)), kv("name", jstr(name)), kv("x", jnum(x, "%.1f")), kv("z", jnum(z, "%.1f")),
            kv("source", jstr(sourcePath or "AutoDrive/ADGraphManager"))
        })
    end

    local ad = _G.AutoDrive
    local graph = _G.ADGraphManager
    if type(ad) ~= "table" then ad = rawget(getfenv(0), "AutoDrive") end
    if type(ad) ~= "table" then
        local wrapper = _G.FS25_AutoDrive or rawget(getfenv(0), "FS25_AutoDrive")
        if type(wrapper) == "table" then ad = wrapper.AutoDrive or wrapper end
    end
    if type(ad) ~= "table" then
        for key, value in pairs(_G) do
            if type(value) == "table" and type(value.GetAvailableDestinations) == "function" then
                ad = value
                adLogOnce("targets-global-ad-discovered", "TARGETS discovered AutoDrive under global key=%s", tostring(key))
                break
            end
        end
    end
    if type(graph) ~= "table" then graph = rawget(getfenv(0), "ADGraphManager") end

    adLogOnce("targets-api-state", "TARGETS AutoDrive=%s GetAvailableDestinations=%s ADGraphManager=%s source=%s",
        tostring(type(ad)), tostring(type(ad) == "table" and type(ad.GetAvailableDestinations)),
        tostring(type(graph)), tostring(sourcePath or "unknown"))

    pcall(function()
        if type(ad) == "table" and type(ad.GetAvailableDestinations) == "function" then
            local destinations = ad:GetAvailableDestinations()
            local destinationCount = 0
            if type(destinations) == "table" then
                for id, destination in pairs(destinations) do
                    destinationCount = destinationCount + 1
                    if type(destination) == "table" then
                        addTarget(destination.id or id, destination.name, destination.x, destination.z)
                    elseif type(destination) == "string" then
                        addTarget(id, destination, nil, nil)
                    end
                end
            end
            adLogOnce("targets-destinations", "TARGETS GetAvailableDestinations returned type=%s count=%d", tostring(type(destinations)), destinationCount)
        elseif type(graph) == "table" then
            local markers = nil
            pcall(function() markers = graph:getMapMarkers() end)
            local markerCount = 0
            if type(markers) == "table" then
                for id, marker in pairs(markers) do
                    markerCount = markerCount + 1
                    local point = nil
                    pcall(function() point = graph:getWayPointById(marker.id) end)
                    addTarget(marker.id or id, marker.name, point ~= nil and point.x or nil, point ~= nil and point.z or nil)
                end
            end
            adLogOnce("targets-markers", "TARGETS ADGraphManager getMapMarkers type=%s count=%d", tostring(type(markers)), markerCount)
        else
            adLogOnce("targets-no-api", "TARGETS neither GetAvailableDestinations nor ADGraphManager fallback available")
        end
    end)

    if #targets == 0 then
        pcall(function()
            local xmlPath = nil
            local saveDir = g_currentMission ~= nil and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.savegameDirectory or nil
            if type(saveDir) == "string" and saveDir ~= "" then
                xmlPath = saveDir .. "/AutoDrive_config.xml"
            else
                local profile = nil
                pcall(function() profile = getUserProfileAppPath() end)
                local index = g_currentMission ~= nil and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.savegameIndex or nil
                if type(profile) == "string" and index ~= nil then
                    xmlPath = profile .. "savegame" .. tostring(index) .. "/AutoDrive_config.xml"
                end
            end

            local xmlId = nil
            pcall(function()
                if type(xmlPath) == "string" and type(fileExists) == "function" and fileExists(xmlPath) then
                    xmlId = loadXMLFile("FarmHand_AD_XML", xmlPath)
                end
            end)

            if xmlId ~= nil then
                local waypoints = {}
                local idString = getXMLString(xmlId, "AutoDrive.waypoints.id")
                local xString = getXMLString(xmlId, "AutoDrive.waypoints.x")
                local zString = getXMLString(xmlId, "AutoDrive.waypoints.z")

                if type(idString) == "string" and type(xString) == "string" and type(zString) == "string" then
                    local ids = string.split(idString, ",")
                    local xs = string.split(xString, ",")
                    local zs = string.split(zString, ",")
                    for i, id in ipairs(ids) do
                        local wpId = tonumber(id)
                        if wpId ~= nil then
                            waypoints[wpId] = { x = tonumber(xs[i]), z = tonumber(zs[i]) }
                        end
                    end
                end

                local markerIndex = 1
                while true do
                    local base = "AutoDrive.mapmarker.mm" .. tostring(markerIndex)
                    local markerId = getXMLFloat(xmlId, base .. ".id")
                    local markerName = getXMLString(xmlId, base .. ".name")
                    if markerId == nil then break end
                    if type(markerName) == "string" and markerName ~= "" then
                        local wp = waypoints[tonumber(markerId) or markerId]
                        addTarget(tonumber(markerId), markerName, wp ~= nil and wp.x or nil, wp ~= nil and wp.z or nil)
                    end
                    markerIndex = markerIndex + 1
                end

                pcall(function() delete(xmlId) end)
                adLogOnce("targets-xml-fallback", "TARGETS XML fallback count=%d path=%s", #targets, tostring(xmlPath))
            else
                adLogOnce("targets-xml-missing", "TARGETS XML fallback file missing path=%s", tostring(xmlPath or "unknown"))
            end
        end)
    end

    adLogOnce("targets-result", "TARGETS returned count=%d names=[%s]", #targets, table.concat(names, ", "))
    table.sort(targets)
    return arr(targets)
end

function FarmHandAutodriveCollector.frame(farmId)
    local vehicles = nil
    local okVehicles = pcall(function() vehicles = g_currentMission.vehicleSystem.vehicles end)
    if not okVehicles or type(vehicles) ~= "table" then
        adLogOnce("vehicles-unavailable", "ERROR vehicle discovery failed: ok=%s type=%s", tostring(okVehicles), type(vehicles))
        vehicles = {}
    else
        local count = 0
        for _ in pairs(vehicles) do count = count + 1 end
    end

    local byFarmland = nil
    if FarmHandEdge ~= nil and type(FarmHandEdge.fieldsByFarmland) == "function" then
        local okFields = pcall(function() byFarmland = FarmHandEdge.fieldsByFarmland() end)
    else
        adLogOnce("fields-helper-missing", "ERROR FarmHandEdge.fieldsByFarmland unavailable")
    end

    local out = {}
    local activeCount = 0
    local seen = {}
    local list = type(vehicles) == "table" and vehicles or {}
    local controlled = controlledVehicle()
    if type(controlled) == "table" then
        seen[controlled] = true
        local copy = {}
        for _, v in pairs(list) do copy[#copy + 1] = v end
        copy[#copy + 1] = controlled
        list = copy
    end
    local scanned = 0
    for _, v in pairs(list) do
        scanned = scanned + 1
        local isControlled = v == controlledVehicle()
        local owner = ownerOf(v)
        if owner ~= farmId and not isControlled then
        elseif isControlled or hasAutoDrive(v) then
            local p = {}
            local id = netId(v)
            p[#p + 1] = kv("id", jint(id))
            local name = nil
            pcall(function() name = v:getFullName() end)
            p[#p + 1] = kv("name", jstr(name))
            local x, z = nodePosition(v.rootNode)
            p[#p + 1] = kv("x", jnum(x, "%.1f"))
            p[#p + 1] = kv("z", jnum(z, "%.1f"))

            local field = nil
            if FarmHandEdge ~= nil and type(FarmHandEdge.fieldAt) == "function" then
                pcall(function() field = FarmHandEdge.fieldAt(x, z, byFarmland) end)
            end
            p[#p + 1] = kv("field", jint(field))

            local sm = adStateModule(v)
            local active = isAutoDriveActive(v)
            if active then activeCount = activeCount + 1 end
            p[#p + 1] = kv("active", jbool(active))
            local mode, targetId, targetName = adRootSettings(sm or {})
            p[#p + 1] = kv("mode", jstr(mode))
            p[#p + 1] = kv("targetId", jint(targetId))
            p[#p + 1] = kv("target", jstr(targetName))
            out[#out + 1] = obj(p)
        end
    end

    return obj({
        '"event":"autodrive"',
        kv("active", jint(activeCount)),
        kv("count", jint(#out)),
        kv("items", arr(out)),
    })
end

local sourcePath = nil
pcall(function()
    local saveDir = g_currentMission ~= nil and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.savegameDirectory or nil
    if type(saveDir) == "string" and saveDir ~= "" then
        sourcePath = saveDir .. "/AutoDrive_config.xml"
    else
        local profile = nil
        pcall(function() profile = getUserProfileAppPath() end)
        local index = g_currentMission ~= nil and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.savegameIndex or nil
        if type(profile) == "string" and index ~= nil then
            sourcePath = profile .. "savegame" .. tostring(index) .. "/AutoDrive_config.xml"
        end
    end
end)
