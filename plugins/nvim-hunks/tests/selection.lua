local h = require("nvim_hunks_tests")
local hunks = require("nvim_hunks")

h.setup(60, 30)
-- trouble's module forwards to `trouble.api`, which EmmyLua can't see through.
---@diagnostic disable-next-line: undefined-field
require("trouble").setup({})

local lines = {}
for line = 1, 40 do
  lines[line] = ("line %d"):format(line)
end
local new = vim.deepcopy(lines)
new[20] = "LINE 20"
new[30] = "LINE 30"

local path = "x.txt"
local root = h.repo(
  { [path] = table.concat(lines, "\n") .. "\n" },
  { [path] = table.concat(new, "\n") .. "\n" }
)

--- Returns the window of the list of hunks.
---@return integer?
local list_win = function()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.w[win].trouble and vim.bo[buf].filetype == "trouble" then
      return win
    end
  end
end

--- Returns the list's rows, without the file's icon.
---@return string[]
local rows = function()
  local buf = vim.api.nvim_win_get_buf(assert(list_win()))
  return vim.tbl_map(
    function(row) return vim.trim(row:gsub("^.*x%.txt", "x.txt")) end,
    vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  )
end

--- Returns the rows from the Visual selection's start to the cursor.
---@return string[]
local selected = function()
  local all = rows()
  return { all[vim.fn.line("v")], all[vim.fn.line(".")] }
end

--- Changes a line of the file outside of Neovim, like a coding agent would,
--- and waits until the list shows the new hunk.
---@param line integer
local change_line = function(line)
  new[line] = ("LINE %d"):format(line)
  local file = assert(io.open(vim.fs.joinpath(root, path), "w"))
  file:write(table.concat(new, "\n") .. "\n")
  file:close()
  local count = #rows()
  hunks.refresh()
  h.wait(function() return #rows() == count + 1 end, "the new hunk is listed")
end

vim.cmd.edit(vim.fs.joinpath(root, path))
vim.api.nvim_win_set_cursor(0, { 20, 0 })
---@diagnostic disable-next-line: undefined-field
require("trouble").open({ mode = "hunks", focus = true, cwd = root })
h.wait(function()
  local win = list_win()
  return win ~= nil
    and rows()[vim.api.nvim_win_get_cursor(win)[1]] == "├╴L20 +1 -1"
end, "the list's cursor is on the hunk")

test("the selected hunks stay selected when hunks are added above", function()
  local win = assert(list_win())
  vim.api.nvim_win_set_cursor(win, { 3, 0 })
  vim.cmd("normal! Vk")
  h.eq(selected(), { "└╴L30 +1 -1", "├╴L20 +1 -1" })

  change_line(5)
  h.wait(
    function()
      return vim.deep_equal(
        selected(),
        { "└╴L30 +1 -1", "├╴L20 +1 -1" }
      )
    end,
    "the selection is back on its hunks"
  )
  h.eq(vim.api.nvim_get_mode().mode, "V")
  vim.cmd("normal! \27")
end)

test("the cursor stays on its hunk when hunks are added above", function()
  local win = assert(list_win())
  vim.api.nvim_win_set_cursor(win, { 4, 0 })
  h.eq(rows()[4], "└╴L30 +1 -1")

  change_line(10)
  h.wait(
    function()
      return rows()[vim.api.nvim_win_get_cursor(win)[1]] == "└╴L30 +1 -1"
    end,
    "the cursor is back on its hunk"
  )
end)
