local h = require("nvim_hunks_tests")

h.setup(60, 30)
-- trouble's module forwards to `trouble.api`, which EmmyLua can't see through.
---@diagnostic disable-next-line: undefined-field
require("trouble").setup({})

local root = h.repo({
  ["loaded.txt"] = "gone\nkept\n",
  ["unloaded.txt"] = "lost\nstays\n",
}, {
  ["loaded.txt"] = "kept\n",
  ["unloaded.txt"] = "stays\n",
})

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

--- Returns the window of trouble's preview.
---@return integer?
local preview_win = function()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.w[win].trouble_preview then return win end
  end
end

--- Moves the cursor of the list to a file's row, as if the user did.
---@param path string
local move_to = function(path)
  local win = assert(list_win())
  local buf = vim.api.nvim_win_get_buf(win)
  for row, text in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if text:find(" " .. path, 1, true) then
      vim.api.nvim_win_set_cursor(win, { row, 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
      return
    end
  end
  error(("no row for %s"):format(path))
end

vim.cmd.cd(root)
vim.cmd.edit(vim.fs.joinpath(root, "loaded.txt"))

---@diagnostic disable-next-line: undefined-field
require("trouble").open({ mode = "hunks", focus = true, cwd = root })
h.wait(function()
  local win = list_win()
  if not win then return false end
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local buf = vim.api.nvim_win_get_buf(win)
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  return line ~= nil and line:find("L1") ~= nil
end, "the list's cursor is on the hunk")
-- The main loop reports the move placing the list's cursor, which headless
-- tests don't run.
vim.api.nvim_exec_autocmds(
  "CursorMoved",
  { buffer = vim.api.nvim_win_get_buf(assert(list_win())) }
)

test("previews show the deleted lines above a file's first line", function()
  local files = { { "unloaded.txt", "stays" }, { "loaded.txt", "kept" } }
  for _, file in ipairs(files) do
    local path, first_line = file[1], file[2]
    move_to(path)
    h.wait(function()
      local win = preview_win()
      local buf = win and vim.api.nvim_win_get_buf(win)
      return buf ~= nil
        and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == first_line
    end, ("%s is previewed"):format(path))
    local preview = assert(preview_win())
    h.wait(function()
      local view = vim.api.nvim_win_call(preview, vim.fn.winsaveview)
      return view.topline == 1 and view.topfill == 1
    end, ("%s's deleted line is shown"):format(path), 500)
  end
end)
