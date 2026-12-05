-- panel.luau (Part 1/2)
local shared = require("./shared.luau")

local PAGE_SIZE = 4

local state = {
	view = "list", -- "list" | "edit" | "logs"
	tasks = {},
	page = 1,
	isEditingExisting = false,
	logTargetName = "",
	logText = "",
	calendarWarning = "",
	controlError = "",
	form = {
		name = "",
		execStart = "",
		triggerType = "calendar",
		calendarPreset = "daily",
		customCalendar = "",
		bootDelay = "30s",
		persistent = true,
	},
}

local rerender

local function isToggleChecked(value)
	return value == true or value == "true"
end

local function refreshTasks()
	shared.listTasks(function(tasks)
		state.tasks = tasks
		local maxPage = math.max(1, math.ceil(#state.tasks / PAGE_SIZE))
		if state.page > maxPage then
			state.page = maxPage
		end
		rerender()
	end)
end

local function controlTask(name, action, unitType)
	state.controlError = ""
	rerender()
	shared.controlUnit(name, action, unitType, function(ok, message)
		if not ok then
			state.controlError = noctalia.tr("list.control_error", { msg = message })
		end
		refreshTasks()
	end)
end

local function updateValidation()
	if state.form.triggerType ~= "calendar" or state.form.calendarPreset ~= "custom" then
		state.calendarWarning = ""
		rerender()
		return
	end
	shared.validateCalendar(state.form.customCalendar, function(valid, msg)
		if valid then
			state.calendarWarning = ""
		else
			state.calendarWarning = noctalia.tr("validation.warning_prefix", { msg = msg })
		end
		rerender()
	end)
end

local function resetForm()
	state.isEditingExisting = false
	state.calendarWarning = ""
	state.form = {
		name = "",
		execStart = "",
		triggerType = "calendar",
		calendarPreset = "daily",
		customCalendar = "",
		bootDelay = "30s",
		persistent = true,
	}
end

local function renderHeader()
	local title = noctalia.tr("header.title")
	if state.view == "edit" then
		title = state.isEditingExisting
			and noctalia.tr("header.edit_title", { name = state.form.name })
			or noctalia.tr("header.new_title")
	elseif state.view == "logs" then
		title = noctalia.tr("header.logs_title", { name = state.logTargetName })
	end

	local rightButtons = {}
	if state.view == "list" then
		table.insert(rightButtons, ui.button({
			text = noctalia.tr("header.refresh"),
			variant = "ghost",
			onClick = function()
				refreshTasks()
			end,
		}))
	end
	table.insert(rightButtons, ui.button({
		text = state.view == "list" and noctalia.tr("header.new_button") or noctalia.tr("header.back_button"),
		variant = state.view == "list" and "primary" or "secondary",
		onClick = function()
			if state.view == "list" then
				resetForm()
				state.view = "edit"
				rerender()
			else
				state.view = "list"
				refreshTasks()
			end
		end,
	}))

	return ui.row({ align = "center" }, {
		ui.label({ text = title }),
		ui.spacer(),
		ui.row({ gap = 6 }, rightButtons),
	})
end

local function renderListView()
	local total = #state.tasks
	if total == 0 then
		return ui.column({ align = "center", padding = 24, gap = 6 }, {
			ui.label({ text = noctalia.tr("list.empty_title") }),
			ui.label({ text = noctalia.tr("list.empty_hint") }),
		})
	end

	local maxPage = math.max(1, math.ceil(total / PAGE_SIZE))
	if state.page > maxPage then
		state.page = maxPage
	end
	local startIdx = (state.page - 1) * PAGE_SIZE + 1
	local endIdx = math.min(total, state.page * PAGE_SIZE)

	local items = {}
	for i = startIdx, endIdx do
		local task = state.tasks[i]
		local hasTimer = (task.timerEnabled == "enabled" or task.timerEnabled == "disabled")
		local isTimerEnabled = (task.timerEnabled == "enabled")

		if i > startIdx then
			table.insert(items, ui.separator())
		end

		local actionRowChildren = {
			ui.button({
				text = noctalia.tr("list.start"),
				onClick = function()
					controlTask(task.name, "start", "service")
				end,
			}),
			ui.button({
				text = noctalia.tr("list.stop"),
				onClick = function()
					controlTask(task.name, "stop", "service")
				end,
			}),
			ui.button({
				text = noctalia.tr("list.restart"),
				onClick = function()
					controlTask(task.name, "restart", "service")
				end,
			}),
			ui.spacer(),
		}

		if hasTimer then
			table.insert(actionRowChildren, ui.row({ align = "center", gap = 6 }, {
				ui.label({ text = noctalia.tr("list.timer") }),
				ui.toggle({
					checked = isTimerEnabled,
					onChange = function(checked)
						local enabled = isToggleChecked(checked)
						controlTask(
							task.name,
							enabled and "enable" or "disable",
							"timer"
						)
					end,
				}),
			}))
		else
			table.insert(actionRowChildren, ui.label({ text = noctalia.tr("list.manual_only") }))
		end

		table.insert(items, ui.column({ gap = 6, padding = 2 }, {
			ui.row({ align = "center" }, {
				ui.column({ gap = 2 }, {
					ui.label({ text = task.name }),
					ui.label({
						text = noctalia.tr("list.status", { active = task.active, timer = task.timerEnabled }),
					}),
				}),
				ui.spacer(),
				ui.row({ gap = 4 }, {
					ui.button({
						text = noctalia.tr("list.edit"),
						variant = "ghost",
						onClick = function()
							state.form = shared.getTaskDetail(task.name)
							state.isEditingExisting = true
							state.view = "edit"
							updateValidation()
						end,
					}),
					ui.button({
						text = noctalia.tr("list.logs"),
						variant = "ghost",
						onClick = function()
							state.logTargetName = task.name
							state.logText = noctalia.tr("logs.loading")
							state.view = "logs"
							rerender()
							shared.getLogs(task.name, function(logs)
								state.logText = logs
								rerender()
							end)
						end,
					}),
					ui.button({
						text = noctalia.tr("list.delete"),
						variant = "secondary",
						onClick = function()
							shared.deleteTask(task.name, refreshTasks)
						end,
					}),
				}),
			}),
			ui.row({ align = "center", gap = 6 }, actionRowChildren),
		}))
	end

	if maxPage > 1 then
		table.insert(items, ui.separator())
		table.insert(items, ui.row({ align = "center" }, {
			ui.button({
				text = noctalia.tr("list.prev_page"),
				variant = state.page > 1 and "secondary" or "ghost",
				onClick = function()
					if state.page > 1 then
						state.page = state.page - 1
						rerender()
					end
				end,
			}),
			ui.spacer(),
			ui.label({
				text = noctalia.tr("list.page_info", {
					page = tostring(state.page),
					maxPage = tostring(maxPage),
					total = tostring(total),
				}),
			}),
			ui.spacer(),
			ui.button({
				text = noctalia.tr("list.next_page"),
				variant = state.page < maxPage and "secondary" or "ghost",
				onClick = function()
					if state.page < maxPage then
						state.page = state.page + 1
						rerender()
					end
				end,
			}),
		}))
	end

	return ui.column({ gap = 6 }, items)
end

-- panel.luau (Part 2/2)

local function renderEditView()
	local formChildren = {
		ui.label({ text = noctalia.tr("form.name_label") }),
	}

	if state.isEditingExisting then
		table.insert(formChildren, ui.label({ text = state.form.name }))
	else
		table.insert(formChildren, ui.input({
			placeholder = noctalia.tr("form.name_placeholder"),
			value = state.form.name,
			onChange = function(val)
				state.form.name = val
			end,
		}))
	end

	table.insert(formChildren, ui.label({ text = noctalia.tr("form.exec_label") }))
	table.insert(formChildren, ui.input({
		placeholder = noctalia.tr("form.exec_placeholder"),
		value = state.form.execStart,
		onChange = function(val)
			state.form.execStart = val
		end,
	}))

	table.insert(formChildren, ui.label({ text = noctalia.tr("form.trigger_label") }))
	table.insert(formChildren, ui.row({ gap = 6 }, {
		ui.button({
			text = noctalia.tr("form.trigger_calendar"),
			variant = state.form.triggerType == "calendar" and "primary" or "secondary",
			onClick = function()
				state.form.triggerType = "calendar"
				updateValidation()
			end,
		}),
		ui.button({
			text = noctalia.tr("form.trigger_boot"),
			variant = state.form.triggerType == "boot" and "primary" or "secondary",
			onClick = function()
				state.form.triggerType = "boot"
				updateValidation()
			end,
		}),
		ui.button({
			text = noctalia.tr("form.trigger_manual"),
			variant = state.form.triggerType == "manual" and "primary" or "secondary",
			onClick = function()
				state.form.triggerType = "manual"
				updateValidation()
			end,
		}),
	}))

	if state.form.triggerType == "calendar" then
		table.insert(formChildren, ui.row({ gap = 6 }, {
			ui.button({
				text = noctalia.tr("form.preset_daily"),
				variant = state.form.calendarPreset == "daily" and "primary" or "ghost",
				onClick = function()
					state.form.calendarPreset = "daily"
					updateValidation()
				end,
			}),
			ui.button({
				text = noctalia.tr("form.preset_hourly"),
				variant = state.form.calendarPreset == "hourly" and "primary" or "ghost",
				onClick = function()
					state.form.calendarPreset = "hourly"
					updateValidation()
				end,
			}),
			ui.button({
				text = noctalia.tr("form.preset_weekly"),
				variant = state.form.calendarPreset == "weekly" and "primary" or "ghost",
				onClick = function()
					state.form.calendarPreset = "weekly"
					updateValidation()
				end,
			}),
			ui.button({
				text = noctalia.tr("form.preset_custom"),
				variant = state.form.calendarPreset == "custom" and "primary" or "ghost",
				onClick = function()
					state.form.calendarPreset = "custom"
					updateValidation()
				end,
			}),
		}))

		if state.form.calendarPreset == "custom" then
			table.insert(formChildren, ui.input({
				placeholder = noctalia.tr("form.custom_placeholder"),
				value = state.form.customCalendar,
				onChange = function(val)
					state.form.customCalendar = val
					updateValidation()
				end,
			}))
		end

		if state.calendarWarning ~= "" then
			table.insert(formChildren, ui.label({
				text = "⚠️ " .. state.calendarWarning,
			}))
		end
	end

	if state.form.triggerType == "boot" then
		table.insert(formChildren, ui.label({ text = noctalia.tr("form.boot_delay_label") }))
		table.insert(formChildren, ui.input({
			placeholder = noctalia.tr("form.boot_delay_placeholder"),
			value = state.form.bootDelay,
			onChange = function(val)
				state.form.bootDelay = val
			end,
		}))
	end

	if state.form.triggerType ~= "manual" then
		table.insert(formChildren, ui.row({ align = "center" }, {
			ui.label({ text = noctalia.tr("form.persistent_label") }),
			ui.spacer(),
			ui.toggle({
				checked = state.form.persistent,
				onChange = function(checked)
					state.form.persistent = isToggleChecked(checked)
					rerender()
				end,
			}),
		}))
	end

	table.insert(formChildren, ui.button({
		text = state.calendarWarning ~= "" and noctalia.tr("form.save_ignore_warning") or noctalia.tr("form.save"),
		variant = state.calendarWarning ~= "" and "secondary" or "primary",
		onClick = function()
			local calExpr = (state.form.calendarPreset == "custom")
				and state.form.customCalendar
				or state.form.calendarPreset

			shared.saveTask({
				name = state.form.name,
				execStart = state.form.execStart,
				triggerType = state.form.triggerType,
				calendar = calExpr,
				bootDelay = state.form.bootDelay,
				persistent = state.form.persistent,
			}, function(ok)
				if ok then
					state.view = "list"
					refreshTasks()
				end
			end)
		end,
	}))

	return ui.column({ gap = 10 }, formChildren)
end

local function renderLogsView()
	return ui.column({ gap = 8 }, {
		ui.row({}, {
			ui.spacer(),
			ui.button({
				text = noctalia.tr("logs.reload"),
				onClick = function()
					shared.getLogs(state.logTargetName, function(logs)
						state.logText = logs
						rerender()
					end)
				end,
			}),
		}),
		ui.label({
			text = state.logText ~= "" and state.logText or noctalia.tr("logs.empty"),
		}),
	})
end

rerender = function()
	local body
	if state.view == "list" then
		body = renderListView()
	elseif state.view == "edit" then
		body = renderEditView()
	else
		body = renderLogsView()
	end

	local children = {
		renderHeader(),
		ui.separator(),
	}
	if state.view == "list" and state.controlError ~= "" then
		table.insert(children, ui.label({ text = state.controlError }))
	end
	table.insert(children, body)
	panel.render(ui.column({ padding = 14, gap = 12 }, children))
end

rerender()
refreshTasks()
