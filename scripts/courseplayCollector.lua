-- FarmHand Telemetry :: Courseplay frame collector
--
-- Widget-only frame for Courseplay workers. Every read is guarded; a missing
-- Courseplay mod or API yields an empty frame, never a throw.

FarmHandCourseplayCollector = {}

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

local function jstr(s)
    if type(s) ~= "string" or s == "" then return "null" end
    return '"' .. esc(s) .. '"'
end
local function jbool(b) if b == nil then return "null" end return b == true and "true" or "false" end
local function jnum(v, fmt) if not finite(v) then return "null" end return string.format(fmt or "%.2f", v) end
local function jint(v) if not finite(v) then return "null" end return string.format("%d", math.floor(v + 0.5)) end
local function kv(k, v) return '"' .. k .. '":' .. v end
local function obj(parts) return "{" .. table.concat(parts, ",") .. "}" end
local function arr(parts) return "[" .. table.concat(parts, ",") .. "]" end

local function seqLen(t)
    if type(t) ~= "table" then return nil end
    local n = 0
    for i, _ in ipairs(t) do n = i end
    if n == 0 then
        for k, _ in pairs(t) do
            if type(k) == "number" and k > n then n = k end
        end
    end
    return n > 0 and n or nil
end

local function firstFiniteNumber(...)
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if finite(v) then return v end
    end
    return nil
end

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

local function jobType(job)
    if type(job) ~= "table" then return nil end
    local classes = {
        "CpAIJobFieldWork", "CpAIJobBaleFinder", "CpAIJobCombineUnloader",
        "CpAIJobSiloLoader", "CpAIJobBunkerSilo", "CpAIJobStreet", "CpAIJob"
    }
    for _, name in ipairs(classes) do
        local g = nil
        pcall(function() g = _G[name] end)
        if type(g) == "table" then
            local hit = false
            pcall(function() hit = job:isa(g) == true end)
            if hit then return "courseplay" end
        end
    end
    return nil
end

local function controlledVehicle()
    local v = nil
    pcall(function() v = g_localPlayer ~= nil and g_localPlayer:getCurrentVehicle() or nil end)
    if v == nil then pcall(function() v = g_currentMission ~= nil and g_currentMission.controlledVehicle or nil end) end
    return v
end

local function isCourseplayVehicle(v, ai, job)
    if type(v) ~= "table" then return false end
    if v == controlledVehicle() then
        if v.spec_cpAIWorker ~= nil or v.spec_cpAIFieldWorker ~= nil then return true end
        pcall(function()
            if type(v.getIsCpActive) == "function" and v:getIsCpActive() == true then ai = true end
        end)
    end
    if jobType(job) == "courseplay" then return true end
    if v.spec_cpAIWorker ~= nil or v.spec_cpAIFieldWorker ~= nil then return true end
    if v.spec_cpJobVehicle ~= nil or v.spec_cpCourseManager ~= nil or v.spec_cpDriveStrategy ~= nil then return true end
    if ai and type(v.getIsCpActive) == "function" then
        local active = false
        pcall(function() active = v:getIsCpActive() == true end)
        if active then return true end
    end
    return false
end

local function cpIsActive(v, ai, job)
    local active = false
    pcall(function()
        if type(v.getIsCpActive) == "function" then active = v:getIsCpActive() == true
        elseif type(v.getIsAIActive) == "function" then active = ai == true and (v.spec_cpAIWorker ~= nil or v.spec_cpAIFieldWorker ~= nil)
        end
    end)
    return active
end

local function cpWaypointProgress(v, job)
    local cp = v.spec_cpAIWorker or v.spec_cpAIFieldWorker
    local done = nil
    local total = nil

    pcall(function()
        local course = nil
        if type(v.getFieldWorkCourse) == "function" then course = v:getFieldWorkCourse()
        elseif type(v.getCpCourses) == "function" then
            local courses = v:getCpCourses()
            if type(courses) == "table" then course = courses[1] end
        end

        if type(course) == "table" then
            if type(course.getCurrentWaypointIx) == "function" then done = course:getCurrentWaypointIx() end
            if type(course.getNumberOfWaypoints) == "function" then total = course:getNumberOfWaypoints()
            elseif type(course.getNumOfWaypoints) == "function" then total = course:getNumOfWaypoints() end
        end
    end)

    if done == nil then pcall(function()
        if type(cp) == "table" then
            done = cp.currentWaypointIx or cp.currentWayPointIx or cp.waypointIx or cp.wayPointIx
            total = cp.numWaypoints or cp.waypointCount or cp.totalWaypoints
        end
    end) end

    done = tonumber(done)
    total = tonumber(total)
    if done ~= nil and total ~= nil and done > total then done = total end
    return done, total
end

local function cpRouteInfo(v, job)
    local routeName = nil
    local routeId = nil

    pcall(function()
        if type(v.getCurrentCpCourseName) == "function" then
            local name = v:getCurrentCpCourseName()
            if type(name) == "string" and name ~= "" then routeName = name end
        end

        local courses = nil
        if type(v.getCpCourses) == "function" then courses = v:getCpCourses()
        elseif type(v.getCourses) == "function" then courses = v:getCourses() end

        if type(courses) == "table" and type(courses[1]) == "table" then
            local course = courses[1]
            if routeName == nil then
                if type(course.getName) == "function" then
                    local name = course:getName()
                    if type(name) == "string" and name ~= "" then routeName = name end
                elseif type(course.name) == "string" then routeName = course.name end
            end
            routeId = course.id or course.courseId or course.routeId
        end

        local cp = v.spec_cpAIWorker or v.spec_cpAIFieldWorker or v.spec_cpCourseManager
        if type(cp) == "table" and routeName == nil then
            local course = cp.course or cp.currentCourse or cp.loadedCourse or cp.activeCourse
            if type(course) == "table" then
                if type(course.getName) == "function" then
                    local name = course:getName()
                    if type(name) == "string" and name ~= "" then routeName = name end
                elseif type(course.name) == "string" then routeName = course.name end
            end
        end

        if routeName == nil and type(job) == "table" then
            local name = job.courseName or job.routeName
            if type(name) == "string" and name ~= "" then routeName = name end
        end
    end)

    if type(routeName) ~= "string" or routeName == "" then routeName = nil end
    if type(routeId) ~= "number" then routeId = nil end
    return routeName, routeId
end

local function cpRootSettings(v, job)
    local p = {}
    local mode = nil
    local driveMode = nil
    local selectedField = nil
    local laneOffset = nil
    local turnMode = nil

    pcall(function()
        local cp = v.spec_cpAIWorker or v.spec_cpAIFieldWorker
        if type(cp) ~= "table" then return end
        if mode == nil then mode = cp.mode end
        if driveMode == nil then driveMode = cp.driveMode end
        if selectedField == nil then selectedField = cp.selectedFieldNumber or cp.fieldNum end
        if laneOffset == nil then laneOffset = cp.laneOffset end
        if turnMode == nil then turnMode = cp.turnMode end
    end)

    local jobDesc = nil
    if job ~= nil then pcall(function() jobDesc = job:getDescription() end) end

    return jobDesc, mode, driveMode, laneOffset, turnMode
end

local cpLogged = {}
local function cpLogOnce(key, fmt, ...)
    key = tostring(key)
    if cpLogged[key] then return end
    cpLogged[key] = true
    local ok, msg = pcall(string.format, fmt, ...)
    print("[FarmHand] CP " .. (ok and msg or tostring(fmt)))
end

function FarmHandCourseplayCollector.frame(farmId)
    local vehicles = nil
    local okVehicles = pcall(function() vehicles = g_currentMission.vehicleSystem.vehicles end)
    if not okVehicles or type(vehicles) ~= "table" then
        cpLogOnce("vehicles-unavailable", "ERROR vehicle discovery failed: ok=%s type=%s", tostring(okVehicles), type(vehicles))
        vehicles = {}
    end
    local byFarmland = nil
    if FarmHandEdge ~= nil and type(FarmHandEdge.fieldsByFarmland) == "function" then
        local okFields = pcall(function() byFarmland = FarmHandEdge.fieldsByFarmland() end)
    else
        cpLogOnce("fields-helper-missing", "ERROR FarmHandEdge.fieldsByFarmland unavailable")
    end

    local out = {}
    local activeCount = 0
    local seen = {}
    local list = type(vehicles) == "table" and vehicles or {}
    local controlled = controlledVehicle()
    if type(controlled) == "table" then
        local copy = {}
        for _, v in pairs(list) do copy[#copy + 1] = v end
        copy[#copy + 1] = controlled
        list = copy
    end
    local scanned = 0
    for _, v in pairs(list) do
        local vid = netId(v)
        local duplicate = seen[v] or (vid ~= nil and seen[vid])
        if not duplicate then
            seen[v] = true
            if vid ~= nil then seen[vid] = true end
            scanned = scanned + 1
            local controlled = v == controlledVehicle()
            local owner = ownerOf(v)
            if owner ~= farmId and not controlled then
            else
                local ai, job = false, nil
                pcall(function() ai = v:getIsAIActive() == true end)
                pcall(function()
                    if type(v.getJob) == "function" then job = v:getJob() end
                    if job == nil and type(v.getCurrentJob) == "function" then job = v:getCurrentJob() end
                end)
                if controlled or isCourseplayVehicle(v, ai, job) then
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

                    local active = cpIsActive(v, ai, job)
                    if active then activeCount = activeCount + 1 end
                    local pointsDone, pointsTotal = cpWaypointProgress(v, job)
                    p[#p + 1] = kv("active", jbool(active))
                    p[#p + 1] = kv("pointsDone", jint(pointsDone))
                    p[#p + 1] = kv("pointsTotal", jint(pointsTotal))
                    local routeName, routeId = cpRouteInfo(v, job)
                    p[#p + 1] = kv("routeName", jstr(routeName))
                    p[#p + 1] = kv("routeId", jint(routeId))
                    local jobDesc, mode, driveMode, laneOffset, turnMode = cpRootSettings(v, job)
                    p[#p + 1] = kv("job", jstr(jobDesc))
                    p[#p + 1] = kv("mode", jstr(mode))
                    p[#p + 1] = kv("driveMode", jstr(driveMode))
                    p[#p + 1] = kv("laneOffset", jnum(laneOffset, "%.2f"))
                    p[#p + 1] = kv("turnMode", jstr(turnMode))
                    out[#out + 1] = obj(p)
                end
            end
        end
    end

    return obj({
        '"event":"courseplay"',
        kv("active", jint(activeCount)),
        kv("count", jint(#out)),
        kv("items", arr(out)),
    })
end

function FarmHandCourseplayCollector.savedRoutesJson()
    local routes = {}
    local names = {}
    local seen = {}

    local function addRoute(id, name, sourcePath)
        if type(name) ~= "string" or name == "" then return end
        name = name:gsub("^%s+", ""):gsub("%s+$", "")
        if name == "" or seen[name] then return end
        seen[name] = true
        names[#names + 1] = name
        routes[#routes + 1] = obj({ kv("id", jint(id)), kv("name", jstr(name)), kv("source", jstr(sourcePath or "Courseplay/Courses/Singleplayer")) })
    end

    local cp = _G.g_Courseplay
    if type(cp) ~= "table" then cp = rawget(getfenv(0), "g_Courseplay") end
    if type(cp) ~= "table" then
        local wrapper = _G.FS25_Courseplay or rawget(getfenv(0), "FS25_Courseplay")
        if type(wrapper) == "table" then cp = wrapper.g_Courseplay or wrapper.Courseplay or wrapper
        end
    end
    if type(cp) ~= "table" then
        for key, value in pairs(_G) do
            if type(value) == "table" and (type(value.courseStorage) == "table" or type(value.courseDir) == "string") then
                cp = value
                cpLogOnce("route-global-discovered", "ROUTES discovered cp under global key=%s", tostring(key))
                break
            end
        end
    end
    local storage = type(cp) == "table" and cp.courseStorage or nil
    cpLogOnce("route-api-state", "ROUTES cp=%s storage=%s rootApi=%s currentViewApi=%s", tostring(type(cp)), tostring(type(storage)), tostring(type(storage) == "table" and type(storage.getRootDirectory)), tostring(type(storage) == "table" and type(storage.getCurrentDirectoryView)))

    if type(storage) == "table" then
        pcall(function() if type(storage.refresh) == "function" then storage:refresh() end end)

        local root = nil
        pcall(function()
            if type(storage.getRootDirectory) == "function" then root = storage:getRootDirectory()
            elseif type(storage.rootDirectory) == "table" then root = storage.rootDirectory end
        end)

        local singleplayer = nil
        pcall(function()
            if type(root) == "table" and type(root.getDirectories) == "function" then
                local dirNames = {}
                for _, dir in pairs(root:getDirectories() or {}) do
                    local dirName = nil
                    pcall(function() dirName = dir:getName() end)
                    if type(dirName) == "string" then dirNames[#dirNames + 1] = dirName end
                    if dirName == "Singleplayer" then singleplayer = dir; break end
                end
                cpLogOnce("route-root-directories", "ROUTES root directories=[%s]", table.concat(dirNames, ", "))
            end
        end)

        if type(singleplayer) == "table" then
            pcall(function() if type(singleplayer.refresh) == "function" then singleplayer:refresh() end end)
            pcall(function()
                if type(singleplayer.getFiles) == "function" then
                    for _, file in ipairs(singleplayer:getFiles() or {}) do
                        local name = nil
                        local fullPath = nil
                        pcall(function() name = file:getName() end)
                        pcall(function() fullPath = file:getFullPath() end)
                        addRoute(nil, name, fullPath)
                    end
                end
            end)
            cpLogOnce("route-singleplayer-state", "ROUTES found Singleplayer; getFiles=%s", tostring(type(singleplayer.getFiles)))
        else
            cpLogOnce("route-singleplayer-missing", "ROUTES Singleplayer directory not found under course storage root")
        end

        if #routes == 0 then
            pcall(function()
                local view = nil
                if type(storage.getCurrentDirectoryView) == "function" then view = storage:getCurrentDirectoryView()
                elseif type(storage.currentDirectoryView) == "table" then view = storage.currentDirectoryView end
                cpLogOnce("route-fallback-view", "ROUTES fallback current view=%s", tostring(type(view)))
                if type(view) ~= "table" then return end

                local entries = nil
                if type(view.getFileViews) == "function" then entries = view:getFileViews()
                elseif type(view.getEntries) == "function" then entries = view:getEntries() end
                for _, entry in pairs(entries or {}) do
                    local name = nil
                    local fullPath = nil
                    pcall(function()
                        if type(entry.isDirectory) == "function" and entry:isDirectory() then return end
                        if type(entry.getName) == "function" then name = entry:getName()
                        elseif type(entry.name) == "string" then name = entry.name end
                        if type(entry.getFullPath) == "function" then fullPath = entry:getFullPath() end
                        if type(fullPath) ~= "string" and type(entry.getEntity) == "function" then
                            local entity = entry:getEntity()
                            if type(entity) == "table" then pcall(function() fullPath = entity:getFullPath() end) end
                        end
                    end)
                    addRoute(nil, name, fullPath)
                end
            end)
        end
    end

    if #routes == 0 then
        pcall(function()
            local profile = nil
            pcall(function() profile = getUserProfileAppPath() end)
            local mapId = nil
            local mapTitle = nil
            pcall(function()
                mapId = g_currentMission.missionInfo.mapId
                mapTitle = g_currentMission.missionInfo.mapTitle or g_currentMission.missionInfo.map.title
            end)

            local courseRoot = nil
            if type(cp) == "table" then
                courseRoot = cp.courseDir
                if type(courseRoot) ~= "string" then
                    local baseDir = cp.baseDir
                    if type(baseDir) == "string" then courseRoot = baseDir .. "Courses" end
                end
            end
            if type(courseRoot) ~= "string" and type(profile) == "string" then
                courseRoot = profile .. "modSettings/FS25_Courseplay/Courses"
            end

            if type(courseRoot) == "string" then
                local candidates = {}
                if mapId ~= nil then candidates[#candidates + 1] = tostring(mapId) end
                if type(mapTitle) == "string" and mapTitle ~= "" then candidates[#candidates + 1] = mapTitle:gsub(" ", "_") end

                for _, mapFolder in ipairs(candidates) do
                    local folder = courseRoot .. "/" .. mapFolder .. "/Singleplayer"
                    local callbackTarget = {
                        fileCallback = function(_, name, isDirectory)
                            if not isDirectory and type(name) == "string" then
                                addRoute(nil, name, folder .. "/" .. name)
                            end
                        end
                    }
                    pcall(function()
                        if type(getFiles) == "function" then
                            getFiles(folder, "fileCallback", callbackTarget)
                        end
                    end)
                    if #routes > 0 then
                        cpLogOnce("route-disk-fallback-found", "ROUTES disk fallback found mapFolder=%s count=%d folder=%s", mapFolder, #routes, folder)
                        break
                    end
                end
            end
        end)
    end

    cpLogOnce("route-result", "ROUTES returned count=%d names=[%s]", #routes, table.concat(names, ", "))
    table.sort(routes)
    return arr(routes)
end

function FarmHandCourseplayCollector.routeSourceJson()
    local sourcePath = nil

    pcall(function()
        local cp = _G.g_Courseplay
        if type(cp) ~= "table" then cp = rawget(getfenv(0), "g_Courseplay") end

        local courseRoot = nil
        if type(cp) == "table" then
            courseRoot = cp.courseDir
            if type(courseRoot) ~= "string" and type(cp.baseDir) == "string" then
                courseRoot = cp.baseDir .. "Courses"
            end
        end

        local mapId = nil
        pcall(function() mapId = g_currentMission.missionInfo.mapId end)

        if type(courseRoot) ~= "string" then
            local profile = nil
            pcall(function() profile = getUserProfileAppPath() end)
            if type(profile) == "string" then
                courseRoot = profile .. "modSettings/FS25_Courseplay/Courses"
            end
        end

        if type(courseRoot) == "string" then
            courseRoot = courseRoot:gsub("\\", "/"):gsub("/$", "")
            if type(mapId) ~= "nil" then
                local mapFolder = tostring(mapId)
                if not courseRoot:lower():match("/" .. mapFolder:lower() .. "$") then
                    courseRoot = courseRoot .. "/" .. mapFolder
                end
            end
            sourcePath = courseRoot .. "/Singleplayer"
        end
    end)

    cpLogOnce("route-source", "ROUTES source=%s", tostring(sourcePath or "unknown"))
    return jstr(sourcePath or "")
end
