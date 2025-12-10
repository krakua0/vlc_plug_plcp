--[[
	Copyright 2025 krakua0

	This program is free software: you can redistribute it and/or modify
	it under the terms of the GNU General Public License as published by
	the Free Software Foundation, either version 3 of the License, or
	(at your option) any later version.

	This program is distributed in the hope that it will be useful,
	but WITHOUT ANY WARRANTY; without even the implied warranty of
	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
	GNU General Public License for more details.

	You should have received a copy of the GNU General Public License
	along with this program.  If not, see <http://www.gnu.org/licenses/>.
]]--

-- VLC Lua Extension: Playlist: Copy Files
-- Save current playlist files as zip archive
-- Install: copy this file to ~/.local/share/vlc/lua/extensions/

-- Made with Claude Sonnet 4.5 & Qwen 3 Max
-- Partially inspired by "surrim/vlc-delete.lua"

--[[
=========================
===> UI Components <====
=========================
]]--

local ui_components = {}

-- Unified span component for colored text
-- Handles both single strings and arrays of strings
function ui_components.create_span(text, color)
	-- Handle single string case
	if type(text) ~= "table" then
		if not color then
			return text
		end
		return string.format('<span color="%s">%s</span>', color, text)
	end
	
	-- Handle array of strings (multiline)
	local single_color = type(color) == "string"
	local spans = {}
	
	for i, msg in ipairs(text) do
		local line_color = single_color and color or (color and color[i])
		if line_color then
			table.insert(spans, string.format('<span color="%s">%s</span>', line_color, msg))
		else
			table.insert(spans, msg)
		end
	end
	
	return table.concat(spans, "<br/>")
end

--[[
========================
===> Configuration <====
========================
]]--

local config = {}

local SYS_PARAMS = {
	title = "Playlist: Copy Files",
	version = "0.1.0",
	author = "krakua",
	url = "https://github.com/krakua/vlc-playlist-zip",
	description = "Save current playlist files (copy or archive)",
	capabilities = {"menu"}
}

local CONFIG = {
	MAX_SAVED_PATHS = 5,
	DEFAULT_FILENAME = "playlist",
	STATUS_READY = "Ready",
	STATUS_CREATING = "Creating archive...",
	STATUS_COPYING = "Copying files...",
}

local STATE = {
	dialog = nil,
	dropdown_paths = nil,
	input_filename = nil,
	health_widget = nil,
	status_text_input = nil,
	saved_paths = {},
	is_posix = nil, -- Will be set on first use
}

-- Safe POSIX detection
local function get_is_posix()
	if STATE.is_posix == nil then
		-- Try multiple methods to detect POSIX
		if package and package.config then
			STATE.is_posix = package.config:sub(1, 1) == "/"
		elseif jit and jit.os then
			STATE.is_posix = jit.os ~= "Windows"
		elseif os.getenv("OS") == "Windows_NT" then
			STATE.is_posix = false
		else
			STATE.is_posix = true -- Default to POSIX
		end
	end
	return STATE.is_posix
end

function config.get_sys_params()
	return SYS_PARAMS
end

function config.get_config()
	return CONFIG
end

function config.get_state()
	return STATE
end

function config.reset_dialog_state()
	STATE.dialog = nil
	STATE.dropdown_paths = nil
	STATE.input_filename = nil
	STATE.health_widget = nil
	STATE.status_text_input = nil
end

function config.add_saved_path(path)
	for _, v in ipairs(STATE.saved_paths) do
		if v == path then return end
	end
	table.insert(STATE.saved_paths, 1, path)
	if #STATE.saved_paths > CONFIG.MAX_SAVED_PATHS then
		table.remove(STATE.saved_paths)
	end
end

--[[
==================
===> Utils <====
==================
]]--

local utils = {}

function utils.escape_pattern(str)
	return str:gsub("([^%w])", "%%%1")
end

function utils.trim(str)
	if not str then return nil end
	return str:match("^%s*(.-)%s*$")
end

function utils.shell_quote(str)
	return "'" .. str:gsub("'", "'\\''") .. "'"
end

function utils.contains(tbl, val)
	for _, v in ipairs(tbl) do
		if v == val then return true end
	end
	return false
end

function utils.map(tbl, fn)
	local result = {}
	for i, v in ipairs(tbl) do
		result[i] = fn(v)
	end
	return result
end

function utils.fold(tbl, init, fn)
	local acc = init
	for _, v in ipairs(tbl) do
		acc = fn(acc, v)
	end
	return acc
end

function utils.all(tbl, pred)
	for _, v in ipairs(tbl) do
		if not pred(v) then return false end
	end
	return true
end

function utils.command_exists(cmd)
	local check = string.format("command -v %s >/dev/null 2>&1", cmd)
	local success, result = pcall(os.execute, check)
	if not success then
		return false
	end
	return result == 0 or result == true
end

function utils.wrap_host_command(cmd)
	return cmd
end

function utils.get_separator()
	return get_is_posix() and "/" or "\\"
end

--[[
====================
===> Playlist <====
====================
]]--

local playlist = {}

function playlist.get_playlist()
	local pl = vlc.playlist.get("playlist")
	return pl and pl.children or {}
end

function playlist.collect_files(items, files)
	files = files or {}
	for _, item in ipairs(items) do
		if item.children then
			playlist.collect_files(item.children, files)
		elseif item.path then
			local path = vlc.strings.decode_uri(item.path)
			if path:match("^file://") then
				path = path:gsub("^file://", "")
				table.insert(files, path)
			end
		end
	end
	return files
end

function playlist.find_common_base(files)
	if #files == 0 then return "/" end
	if #files == 1 then
		local dir = files[1]:match("(.*/)")
		return dir or "/"
	end
	
	local parts = utils.map(files, function(file)
		local p = {}
		for part in file:gmatch("[^/]+") do
			table.insert(p, part)
		end
		return p
	end)
	
	local min_len = utils.fold(parts, math.huge, function(acc, p)
		return math.min(acc, #p)
	end)
	
	local common = {}
	for i = 1, min_len do
		local part = parts[1][i]
		if utils.all(parts, function(p) return p[i] == part end) then
			table.insert(common, part)
		else
			break
		end
	end
	
	if #common == 0 then return "/" end
	
	local common_path = "/" .. table.concat(common, "/")
	local is_all_dirs = utils.all(files, function(file)
		return file:match("^" .. utils.escape_pattern(common_path) .. "/")
	end)
	
	if not is_all_dirs and #common > 0 then
		table.remove(common)
	end
	
	if #common == 0 then return "/" end
	return "/" .. table.concat(common, "/")
end

function playlist.get_default_filename(files, common_dir)
	if common_dir and common_dir ~= "/" then
		local clean_dir = common_dir:gsub("/$", "")
		local basename = clean_dir:match("([^/]+)$")
		if basename and basename ~= "" then
			return basename
		end
	end
	return "playlist"
end

--[[
===================
===> Health <====
===================
]]--

local health = {}

function health.run_all_checks()
	return {
		health.check_os_execute(),
		health.check_zip_command(),
		health.check_flatpak_env(),
		health.check_playlist_files()
	}
end

function health.format_checks(checks)
	local messages = {}
	local colors = {}
	
	for _, check in ipairs(checks) do
		local icon = check.passed and "✓" or (check.required and "✗" or "⚠")
		local color = check.passed and "green" or (check.required and "red" or "orange")
		table.insert(messages, icon .. " " .. check.message)
		table.insert(colors, color)
		vlc.msg.info(string.format("[Health] %s %s", icon, check.message))
	end
	
	return messages, colors
end

function health.check_os_execute()
	local ok = pcall(function() os.execute("true") end)
	return {
		name = "os_execute",
		passed = ok,
		required = true,
		message = ok and "OS command execution available" or "OS command execution blocked"
	}
end

function health.check_zip_command()
	local ok = utils.command_exists("zip")
	return {
		name = "zip",
		passed = ok,
		required = false, -- Not required since we have file copying as default
		message = ok and "zip command found" or "zip command not found (file copying available)"
	}
end

function health.check_flatpak_env()
	local is_flatpak = os.getenv("FLATPAK_ID") ~= nil
	if not is_flatpak then
		return {
			name = "flatpak",
			passed = true,
			required = false,
			message = "Not running in Flatpak"
		}
	end
	
	return {
		name = "flatpak",
		passed = true,
		required = false,
		message = "Flatpak detected (working within sandbox)"
	}
end

function health.check_playlist_files()
	local files = playlist.collect_files(playlist.get_playlist())
	local ok = #files > 0
	return {
		name = "playlist",
		passed = ok,
		required = true,
		message = ok and string.format("%d file(s) in playlist", #files) or "No files in playlist"
	}
end

--[[
====================
===> Archive <====
====================
]]--

local archive = {}

function archive.create_archive_from_files(output, files, base_path)
	-- Create a temporary file with the list of files
	local tmp_file = os.tmpname()
	if not tmp_file then
		return false, "Cannot create temporary file"
	end
	
	local tmp_handle = io.open(tmp_file, "w")
	if not tmp_handle then
		os.remove(tmp_file)
		return false, "Cannot open temporary file for writing"
	end
	
	for _, file in ipairs(files) do
		local rel = file:gsub("^" .. utils.escape_pattern(base_path) .. "/?", "")
		if rel ~= "" then
			tmp_handle:write(rel, "\n")
		end
	end
	tmp_handle:close()
	
	-- Try 7z first if available
	if utils.command_exists("7z") then
		local cmd = string.format('cd %s && 7z a -tzip %s @%s >/dev/null 2>&1',
			utils.shell_quote(base_path),
			utils.shell_quote(output),
			utils.shell_quote(tmp_file))
		
		local exec_cmd = utils.wrap_host_command(cmd)
		local success, result = pcall(os.execute, exec_cmd)
		
		os.remove(tmp_file)
		
		if success and (result == true or result == 0) then
			return true
		end
	end
	
	-- Fall back to zip
	local cmd = string.format('cd %s && zip -q %s -@ < %s >/dev/null 2>&1',
		utils.shell_quote(base_path),
		utils.shell_quote(output),
		utils.shell_quote(tmp_file))
	
	local exec_cmd = utils.wrap_host_command(cmd)
	local success, result = pcall(os.execute, exec_cmd)
	
	os.remove(tmp_file)
	
	if success and (result == true or result == 0) then
		return true
	else
		return false, "archive command failed - possible causes: insufficient disk space, permission denied, or file path issues"
	end
end

function archive.create_archive_recursive(output, base_path)
	-- Try 7z first if available (7z can archive directories recursively)
	if utils.command_exists("7z") then
		local cmd = string.format('cd %s && 7z a -tzip %s . >/dev/null 2>&1',
			utils.shell_quote(base_path),
			utils.shell_quote(output))
		
		local exec_cmd = utils.wrap_host_command(cmd)
		local success, result = pcall(os.execute, exec_cmd)
		
		if success and (result == true or result == 0) then
			return true
		end
	end
	
	-- Fall back to zip with -r flag
	local cmd = string.format('cd %s && zip -qr %s . >/dev/null 2>&1',
		utils.shell_quote(base_path),
		utils.shell_quote(output))
	
	local exec_cmd = utils.wrap_host_command(cmd)
	local success, result = pcall(os.execute, exec_cmd)
	
	if success and (result == true or result == 0) then
		return true
	else
		return false, "archive command failed - possible causes: insufficient disk space, permission denied, or file path issues"
	end
end

-- Keep the original create_archive function for backward compatibility
function archive.create_archive(output, files, base_path)
	return archive.create_archive_from_files(output, files, base_path)
end


function archive.build_output_path(output_dir, filename)
	local separator = utils.get_separator()
	return output_dir .. separator .. filename
end

function archive.copy_files_to_directory(output_dir, files, base_path)
	-- Create output directory
	local mkdir_cmd = string.format("mkdir -p %s", utils.shell_quote(output_dir))
	local success, result = pcall(os.execute, mkdir_cmd)
	if not success or (result ~= true and result ~= 0) then
		return false, "Cannot create output directory"
	end
	
	-- Copy each file preserving directory structure
	for _, file in ipairs(files) do
		local rel = file:gsub("^" .. utils.escape_pattern(base_path) .. "/?", "")
		if rel ~= "" then
			local dest_file = output_dir .. "/" .. rel
			
			-- Create subdirectory if needed
			local dest_dir = dest_file:match("(.*/)")
			if dest_dir then
				local mkdir_sub_cmd = string.format("mkdir -p %s", utils.shell_quote(dest_dir))
				local success_sub, result_sub = pcall(os.execute, mkdir_sub_cmd)
				if not success_sub or (result_sub ~= true and result_sub ~= 0) then
					return false, "Cannot create subdirectory: " .. dest_dir
				end
			end
			
			-- Copy the file
			local copy_cmd = string.format("cp %s %s", utils.shell_quote(file), utils.shell_quote(dest_file))
			local success_copy, result_copy = pcall(os.execute, copy_cmd)
			if not success_copy or (result_copy ~= true and result_copy ~= 0) then
				return false, "Cannot copy file: " .. file
			end
		end
	end
	
	return true
end

function archive.create_playlist_file(playlist_path, files, base_path)
	-- Create playlist file (.m3u)
	local playlist_handle = io.open(playlist_path, "w")
	if not playlist_handle then
		return false, "Cannot create playlist file"
	end
	
	-- Write M3U header
	playlist_handle:write("#EXTM3U\n")
	
	-- Write each file
	for _, file in ipairs(files) do
		local rel = file:gsub("^" .. utils.escape_pattern(base_path) .. "/?", "")
		if rel ~= "" then
			-- Write file path (relative to playlist location)
			playlist_handle:write(rel, "\n")
		end
	end
	
	playlist_handle:close()
	return true
end

--[[
===================
===> Dialog <====
===================
]]--

local dialog = {}

function dialog.create_dialog()
	local state = config.get_state()
	local sys_params = config.get_sys_params()
	
	state.dialog = vlc.dialog(sys_params.title)
	
	local files = playlist.collect_files(playlist.get_playlist())
	local common_dir = playlist.find_common_base(files)
	local default_name = playlist.get_default_filename(files, common_dir)
	local path_options = dialog.build_path_options(common_dir)
	
	local row = 1
	state.dialog:add_label("<b>Save playlist files</b>", 1, row, 4, 1)
	
	row = row + 1
	local health_checks = health.run_all_checks()
	local health_messages, health_colors = health.format_checks(health_checks)
	local health_html = ui_components.create_span(health_messages, health_colors)
	state.health_widget = state.dialog:add_html(health_html, 1, row, 4, 1)
	row = row + 1
	
	dialog.add_path_selector(state.dialog, path_options, row)
	
	row = row + 1
	dialog.add_filename_input(state.dialog, default_name, row)
	
	row = row + 1
	dialog.add_dual_action_buttons(state.dialog, row)
	
	row = row + 1
	state.status_text_input = state.dialog:add_text_input(config.get_config().STATUS_READY, 1, row, 4, 3)
end

function dialog.add_path_selector(dlg, path_options, row)
	local state = config.get_state()
	
	dlg:add_label("Save to directory:", 1, row, 1, 1)
	state.dropdown_paths = dlg:add_dropdown(2, row, 2, 1)
	for _, opt in ipairs(path_options) do
		state.dropdown_paths:add_value(opt.label, opt.index)
	end
end

function dialog.add_filename_input(dlg, default_name, row)
	local state = config.get_state()
	
	dlg:add_label("Folder/Archive name:", 1, row, 1, 1)
	state.input_filename = dlg:add_text_input(default_name, 2, row, 2, 1)
end

function dialog.add_dual_action_buttons(dlg, row)
	dlg:add_button("Archive", save_as_archive, 1, row, 1, 1)
	dlg:add_button("Copy", save_as_copy, 2, row, 1, 1)
	dlg:add_button("Cancel", dialog.close_dialog, 3, row, 1, 1)
end

function dialog.build_path_options(common_dir)
	local state = config.get_state()
	local opts = {}
	local idx = 1
	
	for _, path in ipairs(state.saved_paths) do
		table.insert(opts, {label = "✓ " .. path, path = path, index = idx})
		idx = idx + 1
	end
	
	if common_dir and common_dir ~= "/" then
		table.insert(opts, {label = "📁 " .. common_dir, path = common_dir, index = idx})
		idx = idx + 1
	end
	
	local home = os.getenv("HOME") or os.getenv("USERPROFILE") or "/"
	table.insert(opts, {label = "🏠 " .. home, path = home, index = idx})
	idx = idx + 1
	
	table.insert(opts, {label = "🎵 " .. home .. "/Music", path = home .. "/Music", index = idx})
	idx = idx + 1
	
	table.insert(opts, {label = "🎬 " .. home .. "/Videos", path = home .. "/Videos", index = idx})
	
	return opts
end

function dialog.set_status(msg)
	local state = config.get_state()
	if not state.status_text_input then
		-- Fallback to console logging if widget not available
		vlc.msg.info("Status: " .. tostring(msg))
		return
	end
	
	local text = type(msg) == "table" and table.concat(msg, "\n") or msg
	state.status_text_input:set_text(text)
end

function dialog.close_dialog()
	local state = config.get_state()
	if state.dialog then
		state.dialog:delete()
		state.dialog = nil
	end
	-- vlc.deactivate() is called by VLC, not by the extension
end

function dialog.get_selected_path()
	local state = config.get_state()
	if not state.dropdown_paths then
		return nil, "No path selector available"
	end
	
	local selected_idx = state.dropdown_paths:get_value()
	local path_options = dialog.build_path_options(playlist.find_common_base(playlist.collect_files(playlist.get_playlist())))
	if not path_options[selected_idx] then
		return nil, "Invalid directory selection"
	end
	
	return path_options[selected_idx].path, nil
end

function dialog.get_filename()
	local state = config.get_state()
	if not state.input_filename then
		return nil, "No filename input available"
	end
	
	return state.input_filename:get_text(), nil
end

--[[
==============================
===> VLC Called Functions <===
==============================
]]--

function descriptor()
	local sys_params = config.get_sys_params()
	return {
		title = sys_params.title .. " (".. sys_params.version ..")",
		version = sys_params.version,
		author = sys_params.author,
		description = sys_params.description,
		capabilities = sys_params.capabilities
	}
end

--[[
=======================
===> Lifecycle <===
=======================
]]--

function activate()
	pcall(function()
		dialog.create_dialog()
	end)
end

function deactivate()
	if STATE.dialog then
		STATE.dialog:delete()
		STATE.dialog = nil
	end
	config.reset_dialog_state()
end

function close()
	dialog.close_dialog()
end

function menu()
	return {"Save Playlist as Zip"}
end

function trigger_menu(id)
	activate()
end

--[[
========================
===> Core Functions <===
========================
]]--

function save_as_copy()
	local filename, filename_err = dialog.get_filename()
	if filename_err then
		dialog.set_status("Error: " .. filename_err)
		return
	end
	
	if filename == "" then
		dialog.set_status("Error: No name specified")
		return
	end
	
	local output_dir, path_err = dialog.get_selected_path()
	if path_err then
		dialog.set_status("Error: " .. path_err)
		return
	end
	
	local files = playlist.collect_files(playlist.get_playlist())
	if #files == 0 then
		dialog.set_status("Error: No files in playlist")
		return
	end
	
	local base_path = playlist.find_common_base(files)
	
	dialog.set_status(config.get_config().STATUS_COPYING)
	local output_dir_final = output_dir .. "/" .. filename
	local success, err = archive.copy_files_to_directory(output_dir_final, files, base_path)
	
	if success then
		-- Create playlist file
		local playlist_name = filename .. ".m3u"
		local playlist_path = output_dir_final .. "/" .. playlist_name
		local playlist_success, playlist_err = archive.create_playlist_file(playlist_path, files, base_path)
		
		config.add_saved_path(output_dir)
		if playlist_success then
			dialog.set_status("✓ Files copied and playlist created: " .. output_dir_final)
			vlc.msg.info("Playlist files and .m3u file copied to: " .. output_dir_final)
		else
			dialog.set_status("✓ Files copied (playlist creation failed): " .. output_dir_final)
			vlc.msg.warn("Files copied but playlist creation failed: " .. (playlist_err or "unknown"))
		end
	else
		dialog.set_status("✗ Failed: " .. (err or "unknown error"))
		vlc.msg.err("File copying failed: " .. (err or "unknown"))
	end
end

function save_as_archive()
	local filename, filename_err = dialog.get_filename()
	if filename_err then
		dialog.set_status("Error: " .. filename_err)
		return
	end
	
	if filename == "" then
		dialog.set_status("Error: No name specified")
		return
	end
	
	-- Ensure .zip extension
	local validated_filename = filename
	if not filename:match("%.zip$") then
		validated_filename = filename .. ".zip"
	end
	
	local output_dir, path_err = dialog.get_selected_path()
	if path_err then
		dialog.set_status("Error: " .. path_err)
		return
	end
	
	local files = playlist.collect_files(playlist.get_playlist())
	if #files == 0 then
		dialog.set_status("Error: No files in playlist")
		return
	end
	
	local base_path = playlist.find_common_base(files)
	
	-- Create temporary directory for archive contents
	local temp_dir = os.tmpname()
	if not temp_dir then
		dialog.set_status("✗ Failed: Cannot create temporary directory")
		return
	end
	
	-- Create the temp directory
	local mkdir_cmd = string.format("mkdir -p %s", utils.shell_quote(temp_dir))
	local success, result = pcall(os.execute, mkdir_cmd)
	if not success or (result ~= true and result ~= 0) then
		dialog.set_status("✗ Failed: Cannot create temporary directory")
		return
	end
	
	-- Copy files to temporary directory
	dialog.set_status(config.get_config().STATUS_COPYING .. " (preparing archive)")
	local copy_success, copy_err = archive.copy_files_to_directory(temp_dir, files, base_path)
	
	if not copy_success then
		-- Clean up temp directory
		os.execute("rm -rf " .. utils.shell_quote(temp_dir))
		dialog.set_status("✗ Failed: " .. (copy_err or "cannot prepare archive contents"))
		vlc.msg.err("Archive preparation failed: " .. (copy_err or "unknown"))
		return
	end
	
	-- Create playlist file in temporary directory
	local playlist_name = filename .. ".m3u"
	local playlist_path = temp_dir .. "/" .. playlist_name
	local playlist_success, playlist_err = archive.create_playlist_file(playlist_path, files, base_path)
	if not playlist_success then
		vlc.msg.warn("Playlist creation failed in temp directory: " .. (playlist_err or "unknown"))
	end
	
	-- Create archive from temporary directory
	dialog.set_status(config.get_config().STATUS_CREATING)
	local output = archive.build_output_path(output_dir, validated_filename)
	
	-- Create archive directly from temporary directory (recursive)
	local archive_success, archive_err = archive.create_archive_recursive(output, temp_dir)
	
	-- Clean up temporary directory
	os.execute("rm -rf " .. utils.shell_quote(temp_dir))
	
	if archive_success then
		config.add_saved_path(output_dir)
		dialog.set_status("✓ Archive with playlist saved: " .. output)
		vlc.msg.info("Archive with .m3u file saved to: " .. output)
	else
		dialog.set_status("✗ Failed: " .. (archive_err or "archive creation failed"))
		vlc.msg.err("Archive creation failed: " .. (archive_err or "unknown"))
	end
end

--[[
============================
===> VLC Event Handlers <===
============================
]]--

function meta_changed()
end

function input_changed()
end

function playing_changed()
end

function probe()
end

function parse()
end