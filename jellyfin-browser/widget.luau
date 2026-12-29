--!nonstrict

local VOLUME_STEP = 5

local showLabel = noctalia.getConfig("show_label") == true
local volumeAdjustPending = false
local pendingVolumeDelta = 0
local lastVolume = nil
local volumeOverlayTicks = 0

local function render()
    barWidget.setGlyph("device-tv")
    if volumeOverlayTicks > 0 and lastVolume ~= nil then
        barWidget.setText(tostring(lastVolume) .. "%")
    else
        barWidget.setText(showLabel and "Jellyfin" or "")
    end
    if lastVolume ~= nil then
        barWidget.setTooltip("Open Jellyfin Browser · Volume " .. tostring(lastVolume) .. "%")
    else
        barWidget.setTooltip("Open Jellyfin Browser")
    end
end

local function applyPendingVolumeDelta()
    if volumeAdjustPending or pendingVolumeDelta == 0 then
        return
    end
    if not noctalia.commandExists("socat") then
        pendingVolumeDelta = 0
        return
    end

    local dataDir = noctalia.pluginDataDir()
    if type(dataDir) ~= "string" or dataDir == "" then
        pendingVolumeDelta = 0
        return
    end
    local socketPath = dataDir:gsub("/+$", "") .. "/mpv.sock"

    local delta = pendingVolumeDelta
    pendingVolumeDelta = 0
    volumeAdjustPending = true

    local getPayload = '{"command":["get_property","volume"]}\n'
    local script = 'printf "%s" "$1" | socat -t 0.1 -T 0.3 - "UNIX-CONNECT:$2" 2>/dev/null'
    local accepted = noctalia.runAsync({
        "sh",
        "-c",
        script,
        "jellyfin-browser",
        getPayload,
        socketPath,
    }, function(result)
        if result.exitCode ~= 0 or result.timedOut then
            volumeAdjustPending = false
            pendingVolumeDelta = 0
            return
        end

        local currentVolume = nil
        local stdout = result.stdout or ""
        for line in stdout:gmatch("[^\r\n]+") do
            local parsed = noctalia.json.decode(line)
            if type(parsed) == "table" and parsed.error == "success" and tonumber(parsed.data) ~= nil then
                currentVolume = tonumber(parsed.data)
                break
            end
        end
        if currentVolume == nil then
            volumeAdjustPending = false
            pendingVolumeDelta = 0
            return
        end

        local nextVolume = math.max(0, math.min(100, math.floor(currentVolume + delta + 0.5)))
        local commands = {
            noctalia.json.encode({ command = { "set_property", "volume", nextVolume } }),
        }
        if delta > 0 and nextVolume > 0 then
            table.insert(commands, noctalia.json.encode({ command = { "set_property", "mute", false } }))
        end
        local setPayload = table.concat(commands, "\n") .. "\n"

        local setAccepted = noctalia.runAsync({
            "sh",
            "-c",
            script,
            "jellyfin-browser",
            setPayload,
            socketPath,
        }, function(setResult)
            volumeAdjustPending = false
            if setResult.exitCode == 0 and not setResult.timedOut then
                lastVolume = nextVolume
                volumeOverlayTicks = 2
                render()
            end
            if pendingVolumeDelta ~= 0 then
                applyPendingVolumeDelta()
            end
        end)
        if not setAccepted then
            volumeAdjustPending = false
        end
    end)

    if not accepted then
        volumeAdjustPending = false
        pendingVolumeDelta = 0
    end
end

function onClick()
    noctalia.togglePanel("ktkr3d/jellyfin-browser:panel")
end

function onScroll(axis, steps, _startsGesture)
    if axis ~= "vertical" or type(steps) ~= "number" or steps == 0 then
        return
    end
    -- Negative steps scroll up (increase volume); positive steps scroll down (decrease volume).
    pendingVolumeDelta += -steps * VOLUME_STEP
    applyPendingVolumeDelta()
end

function update()
    noctalia.setUpdateInterval(1000)
    if volumeOverlayTicks > 0 then
        volumeOverlayTicks -= 1
    end
    render()
end
