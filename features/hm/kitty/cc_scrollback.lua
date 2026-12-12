-- nvim side of the Claude Code transcript view (see cc_scrollback.py). The
-- keys follow kitty-scrollback.nvim so both views feel the same:
--
--   menu (only if the session has subagents, and only for the full view)
--     <CR>     open the conversation on the cursor line
--     q, <C-c> quit
--   transcript (read-only)
--     <leader>y / <leader>Y / <leader>yy   yank to the system clipboard
--     y (plain yank)                       open the paste window with the text
--     a i A I                              open the paste window
--     <C-CR> / <S-CR> (visual)             send the selection: submit / paste
--     - or <BS>                            back to the menu
--     q, <C-c>                             quit
--     g?                                   show these keys
--   paste window (editable)
--     <C-CR>   paste into the Claude prompt and submit it
--     <S-CR>   paste into the Claude prompt, do not submit (:w does the same)
--     q        back to the transcript (normal mode); <C-c> quits
--
-- Environment from the cc-scrollback launcher:
--   CC_SCROLLBACK_PY          cc_transcript.py, the transcript renderer
--   CC_SCROLLBACK_TRANSCRIPT  the session transcript (.jsonl)
--   CC_SCROLLBACK_MODE        "all" (full conversation) or "last" (newest turn)
--   CC_SCROLLBACK_WINDOW      id of the kitty window that runs Claude Code
local py = vim.env.CC_SCROLLBACK_PY
local transcript = vim.env.CC_SCROLLBACK_TRANSCRIPT
local target = vim.env.CC_SCROLLBACK_WINDOW
local last = vim.env.CC_SCROLLBACK_MODE == "last"
if not py or not transcript or not target then
	return
end

local HELP = "<C-CR> submit | <S-CR> or :w paste | q back | <C-c> quit"
local buf = vim.api.nvim_get_current_buf()
local menu_buf, paste_buf, paste_win

local function quit()
	vim.cmd("qall!")
end

-- Run the renderer. The text goes from its stdout into a buffer and never
-- to a file: a transcript can hold secrets. -P keeps the script directory
-- (/nix/store when deployed, about 170k entries) off sys.path.
local function renderer(args)
	local cmd = vim.list_extend({ "python3", "-P", py }, args)
	local res = vim.system(cmd, { text = true }):wait()
	if res.code ~= 0 then
		vim.notify("cc-scrollback: renderer failed: " .. (res.stderr or ""), vim.log.levels.ERROR)
		return nil
	end
	return res.stdout
end

-- A scratch buffer: with buftype=nofile nvim attaches no LSP client and
-- writes no swap or undo file.
local function scratch(b, name)
	vim.bo[b].buftype = "nofile"
	vim.bo[b].bufhidden = "hide"
	vim.bo[b].swapfile = false
	vim.api.nvim_buf_set_name(b, name)
end

local function fill(b, lines)
	vim.bo[b].readonly = false
	vim.bo[b].modifiable = true
	vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
	vim.bo[b].modifiable = false
	vim.bo[b].readonly = true
end

local function show(path, only_last)
	local out = renderer(only_last and { "--last", path } or { path })
	if not out then
		return
	end
	local lines = vim.split(out, "\n")
	while #lines > 1 and lines[#lines] == "" do
		table.remove(lines)
	end
	fill(buf, lines)
	vim.api.nvim_set_current_buf(buf)
	if vim.bo[buf].filetype ~= "markdown" then
		vim.bo[buf].filetype = "markdown"
	end
	-- Start at the newest output, as kitty-scrollback.nvim does.
	vim.cmd("normal! Gzb")
end

local function send(text, submit)
	text = text:gsub("\n+$", "")
	if text == "" then
		return
	end
	local base = { "kitten", "@", "send-text", "--match", "id:" .. target }
	-- Bracketed paste keeps a multi-line text one paste in the Claude prompt,
	-- instead of a submit at each newline.
	local paste = vim.list_extend(vim.list_slice(base), { "--bracketed-paste=auto", "--stdin" })
	local res = vim.system(paste, { stdin = text }):wait()
	if res.code ~= 0 then
		vim.notify("cc-scrollback: send-text failed: " .. (res.stderr or ""), vim.log.levels.ERROR)
		return
	end
	if submit then
		vim.system(vim.list_extend(vim.list_slice(base), { "\\r" })):wait()
	end
	quit()
end

local function open_paste(lines)
	if not (paste_buf and vim.api.nvim_buf_is_valid(paste_buf)) then
		paste_buf = vim.api.nvim_create_buf(false, true)
		-- acwrite: ":w" runs the BufWriteCmd below instead of writing a file.
		vim.bo[paste_buf].buftype = "acwrite"
		vim.api.nvim_buf_set_name(paste_buf, "claude-paste")
		local function text()
			return table.concat(vim.api.nvim_buf_get_lines(paste_buf, 0, -1, false), "\n")
		end
		local function map(lhs, submit)
			vim.keymap.set({ "n", "i" }, lhs, function()
				vim.cmd("stopinsert")
				send(text(), submit)
			end, { buffer = paste_buf })
		end
		map("<C-CR>", true)
		map("<S-CR>", false)
		vim.keymap.set("n", "q", function()
			vim.api.nvim_win_close(paste_win, true)
		end, { buffer = paste_buf, nowait = true })
		vim.keymap.set({ "n", "i" }, "<C-c>", quit, { buffer = paste_buf })
		vim.api.nvim_create_autocmd("BufWriteCmd", {
			buffer = paste_buf,
			callback = function()
				send(text(), false)
			end,
		})
	end
	if lines then
		vim.api.nvim_buf_set_lines(paste_buf, 0, -1, false, lines)
		vim.bo[paste_buf].modified = false
	end
	if not (paste_win and vim.api.nvim_win_is_valid(paste_win)) then
		local height = math.max(3, math.min(12, vim.api.nvim_buf_line_count(paste_buf)))
		paste_win = vim.api.nvim_open_win(paste_buf, true, {
			relative = "editor",
			width = vim.o.columns - 4,
			height = height,
			row = vim.o.lines - height - 4,
			col = 1,
			border = "rounded",
			title = " Paste to Claude ",
			footer = " " .. HELP .. " ",
		})
	else
		vim.api.nvim_set_current_win(paste_win)
	end
end

local function selection()
	local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = vim.fn.mode() })
	return table.concat(lines, "\n")
end

local function to_menu()
	if menu_buf then
		vim.api.nvim_set_current_buf(menu_buf)
	end
end

scratch(buf, "claude-transcript")
local function map(mode, lhs, rhs)
	vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true })
end
map("n", "q", quit)
map({ "n", "x" }, "<C-c>", quit)
map("n", "-", to_menu)
map("n", "<BS>", to_menu)
map("x", "<leader>y", '"+y')
map("x", "<leader>Y", '"+Y')
map("n", "<leader>y", '"+y')
map("n", "<leader>Y", '"+y$')
map("n", "<leader>yy", '"+yy')
map("x", "<C-CR>", function()
	send(selection(), true)
end)
map("x", "<S-CR>", function()
	send(selection(), false)
end)
for _, key in ipairs({ "a", "i", "A", "I" }) do
	map("n", key, function()
		open_paste(nil)
		vim.cmd("startinsert!")
	end)
end
map("n", "g?", function()
	vim.notify(table.concat({
		"transcript: <leader>y clipboard | y to paste window | a/i paste window | - menu | q quit",
		"visual: <C-CR> submit selection | <S-CR> paste selection",
		"paste window: " .. HELP,
	}, "\n"))
end)

-- A plain yank (unnamed register) opens the paste window with the text.
-- Yanks to a named register, the clipboard included, only copy.
vim.api.nvim_create_autocmd("TextYankPost", {
	buffer = buf,
	callback = function()
		local ev = vim.v.event
		if ev.operator == "y" and ev.regname == "" then
			local lines = vim.deepcopy(ev.regcontents)
			vim.schedule(function()
				open_paste(lines)
			end)
		end
	end,
})

-- The menu: line 1 is a hint, line 2 is empty, then one conversation per
-- line. Each agent line: start time, agent type, the task label that the
-- caller gave it, and the first line of its final answer.
local function open_menu(agents)
	local paths = { [3] = transcript }
	local lines =
		{ "Claude transcript: <CR> open | q quit | in a transcript: - back here", "", "main   Main conversation" }
	for _, a in ipairs(agents) do
		local line = string.format("%s  %s  %s", a.started, a.type, a.description)
		if not a.finished then
			line = line .. " [running]"
		end
		if a.result ~= "" then
			line = line .. ": " .. a.result
		end
		lines[#lines + 1] = line
		paths[#lines] = a.path
	end
	menu_buf = vim.api.nvim_create_buf(false, true)
	scratch(menu_buf, "claude-conversations")
	fill(menu_buf, lines)
	local function mmap(lhs, rhs)
		vim.keymap.set("n", lhs, rhs, { buffer = menu_buf, nowait = true })
	end
	mmap("q", quit)
	mmap("<C-c>", quit)
	mmap("<CR>", function()
		local path = paths[vim.api.nvim_win_get_cursor(0)[1]]
		if path then
			show(path, false)
		end
	end)
	vim.api.nvim_set_current_buf(menu_buf)
	vim.wo.wrap = false
	vim.wo.cursorline = true
	vim.api.nvim_win_set_cursor(0, { 3, 0 })
end

local agents = {}
if not last then
	local out = renderer({ "--list", transcript })
	local ok, decoded = pcall(vim.json.decode, out or "[]")
	agents = ok and decoded or {}
end
if #agents > 0 then
	open_menu(agents)
else
	show(transcript, last)
end
