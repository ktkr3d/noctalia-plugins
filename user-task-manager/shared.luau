-- shared.luau
local M = {}

local function getUnitDir(): string
	return noctalia.expandPath("~/.config/systemd/user/")
end

function M.getPrefix(): string
	local ok, val = pcall(function()
		return noctalia.getConfig and noctalia.getConfig("unit_prefix")
	end)
	if ok and type(val) == "string" and val ~= "" then
		return val
	end
	return "user-task-"
end

-- スケジュール文字列のバリデーション (非同期)
function M.validateCalendar(expr: string, cb: (boolean, string) -> ())
	if not expr or expr == "" then
		cb(false, noctalia.tr("validation.empty"))
		return
	end
	noctalia.runAsync({ "systemd-analyze", "calendar", expr }, function(res)
		local code = res.exitCode or res.code or 1
		if code == 0 then
			cb(true, "")
		else
			local err = (res.stderr and res.stderr ~= "" and res.stderr) or res.stdout or "Invalid calendar syntax"
			cb(false, err:gsub("^%s+", ""):gsub("%s+$", ""))
		end
	end)
end

-- タスク一覧取得 (非同期)
function M.listTasks(cb: ({ any }) -> ())
	local prefix = M.getPrefix()
	local unitDir = getUnitDir()
	noctalia.mkdirAll(unitDir)

	local files = noctalia.listDir(unitDir) or {}
	local names = {}
	local escapedPrefix = prefix:gsub("([%-%.%+%[%]%(%)%$%^%%%?%*])", "%%%1")

	for _, file in ipairs(files) do
		local fname = type(file) == "table" and file.name or tostring(file)
		if fname:match("^" .. escapedPrefix .. ".+%.service$") then
			local name = fname:gsub("^" .. escapedPrefix, ""):gsub("%.service$", "")
			table.insert(names, name)
		end
	end
	table.sort(names)

	if #names == 0 then
		cb({})
		return
	end

	local tasks = {}
	local remaining = #names

	for i, name in ipairs(names) do
		local svcUnit = prefix .. name .. ".service"
		local tmrUnit = prefix .. name .. ".timer"

		noctalia.runAsync({ "systemctl", "--user", "is-active", svcUnit }, function(actRes)
			local activeState = (actRes.stdout or "inactive"):gsub("%s+", "")
			noctalia.runAsync({ "systemctl", "--user", "is-enabled", tmrUnit }, function(enRes)
				local timerState = (enRes.stdout or "none"):gsub("%s+", "")
				if timerState == "" then
					timerState = "none"
				end
				tasks[i] = {
					name = name,
					active = activeState,
					timerEnabled = timerState,
				}
				remaining = remaining - 1
				if remaining == 0 then
					cb(tasks)
				end
			end)
		end)
	end
end

-- 既存ユニットファイルの詳細読み込み
function M.getTaskDetail(name: string)
	local baseName = M.getPrefix() .. name
	local unitDir = getUnitDir()
	local detail = {
		name = name,
		execStart = "",
		workingDirectory = "",
		serviceType = "simple",
		triggerType = "manual",
		calendarPreset = "daily",
		customCalendar = "",
		bootDelay = "30s",
		persistent = true,
	}

	local svcContent = noctalia.readFile(unitDir .. baseName .. ".service")
	if svcContent then
		local exec = svcContent:match("ExecStart=([^\r\n]+)")
		if exec then
			detail.execStart = exec
		end
		local workingDirectory = svcContent:match("WorkingDirectory=([^\r\n]+)")
		if workingDirectory then
			detail.workingDirectory = workingDirectory
		end
		local serviceType = svcContent:match("Type=([^\r\n]+)")
		if serviceType then
			detail.serviceType = serviceType
		end
	end

	local tmrContent = noctalia.readFile(unitDir .. baseName .. ".timer")
	if tmrContent then
		local onBoot = tmrContent:match("OnBootSec=([^\r\n]+)")
		local onCal = tmrContent:match("OnCalendar=([^\r\n]+)")
		local persist = tmrContent:match("Persistent=([^\r\n]+)")

		if onBoot then
			detail.triggerType = "boot"
			detail.bootDelay = onBoot
		elseif onCal then
			detail.triggerType = "calendar"
			if onCal == "daily" or onCal == "hourly" or onCal == "weekly" then
				detail.calendarPreset = onCal
			else
				detail.calendarPreset = "custom"
				detail.customCalendar = onCal
			end
		end
		if persist then
			detail.persistent = (persist == "true")
		end
	end

	return detail
end

-- タスクの作成・更新
function M.saveTask(params, cb: (boolean) -> ())
	local prefix = M.getPrefix()
	local cleanName = params.name:gsub("[^%w%-_]", "")
	if cleanName == "" or params.execStart == "" then
		cb(false)
		return
	end

	local unitDir = getUnitDir()
	noctalia.mkdirAll(unitDir)

	local baseName = prefix .. cleanName
	local servicePath = unitDir .. baseName .. ".service"
	local timerPath = unitDir .. baseName .. ".timer"

	local serviceLines = {
		"[Unit]",
		"Description=Noctalia User Task: " .. cleanName,
		"",
		"[Service]",
		"Type=" .. (params.serviceType or "simple"),
	}
	if params.workingDirectory and params.workingDirectory ~= "" then
		table.insert(serviceLines, "WorkingDirectory=" .. params.workingDirectory)
	end
	table.insert(serviceLines, "ExecStart=" .. params.execStart)
	table.insert(serviceLines, "")
	table.insert(serviceLines, "[Install]")
	table.insert(serviceLines, "WantedBy=default.target")
	local serviceContent = table.concat(serviceLines, "\n") .. "\n"

	noctalia.writeFile(servicePath, serviceContent)

	if params.triggerType == "boot" or params.triggerType == "calendar" then
		local timerLines = {
			"[Unit]",
			"Description=Timer for " .. baseName,
			"",
			"[Timer]",
		}
		if params.triggerType == "boot" then
			local delay = (params.bootDelay and params.bootDelay ~= "") and params.bootDelay or "0s"
			table.insert(timerLines, "OnBootSec=" .. delay)
		elseif params.triggerType == "calendar" then
			table.insert(timerLines, "OnCalendar=" .. params.calendar)
		end

		table.insert(timerLines, "Persistent=" .. (params.persistent and "true" or "false"))
		table.insert(timerLines, "")
		table.insert(timerLines, "[Install]")
		table.insert(timerLines, "WantedBy=timers.target")

		noctalia.writeFile(timerPath, table.concat(timerLines, "\n") .. "\n")
	else
		if noctalia.fileExists(timerPath) then
			noctalia.removeFile(timerPath)
		end
	end

	noctalia.runAsync({ "systemctl", "--user", "daemon-reload" }, function()
		cb(true)
	end)
end

-- 制御操作 (start / stop / restart / enable / disable)
function M.controlUnit(name: string, action: string, unitType: string, cb: (boolean, string) -> ())
	local target = M.getPrefix() .. name .. "." .. (unitType or "service")
	local cmd
	if action == "enable" then
		cmd = { "systemctl", "--user", "enable", "--now", target }
	elseif action == "disable" then
		cmd = { "systemctl", "--user", "disable", "--now", target }
	else
		cmd = { "systemctl", "--user", action, target }
	end
	local accepted = noctalia.runAsync(cmd, function(res)
		local exitCode = res.exitCode or 1
		if exitCode ~= 0 or res.timedOut then
			local message = (res.stderr and res.stderr ~= "" and res.stderr) or res.stdout or ""
			message = message:gsub("^%s+", ""):gsub("%s+$", "")
			if message == "" then
				message = "exit code " .. tostring(exitCode)
			end
			cb(false, message)
			return
		end
		cb(true, "")
	end)
	if not accepted then
		cb(false, noctalia.tr("list.control_start_failed"))
	end
end

-- 削除処理
function M.deleteTask(name: string, cb: () -> ())
	local baseName = M.getPrefix() .. name
	local unitDir = getUnitDir()
	noctalia.runAsync(
		{ "systemctl", "--user", "disable", "--now", baseName .. ".timer", baseName .. ".service" },
		function()
			if noctalia.fileExists(unitDir .. baseName .. ".service") then
				noctalia.removeFile(unitDir .. baseName .. ".service")
			end
			if noctalia.fileExists(unitDir .. baseName .. ".timer") then
				noctalia.removeFile(unitDir .. baseName .. ".timer")
			end
			noctalia.runAsync({ "systemctl", "--user", "daemon-reload" }, function()
				if cb then cb() end
			end)
		end
	)
end

-- ログ取得 (journalctl)
function M.getLogs(name: string, cb: (string) -> ())
	local unit = M.getPrefix() .. name .. ".service"
	local ok, val = pcall(function()
		return noctalia.getConfig and noctalia.getConfig("log_lines")
	end)
	local lines = (ok and type(val) == "number") and val or 50
	noctalia.runAsync(
		{ "journalctl", "--user", "-u", unit, "-n", tostring(lines), "--no-pager", "-o", "short-iso" },
		function(res)
			cb(res.stdout or "")
		end
	)
end

return M
