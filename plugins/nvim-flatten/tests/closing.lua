local flatten = require("nvim_flatten")

---@param actual any
---@param expected any
---@param message? string
local eq = function(actual, expected, message)
  if vim.deep_equal(actual, expected) then return end
  error(
    ("%s\n--- expected\n%s\n--- actual\n%s"):format(
      message or "values differ",
      vim.inspect(expected),
      vim.inspect(actual)
    ),
    2
  )
end

-- Terminals are hidden while they're swallowed, as in the config.
vim.api.nvim_create_autocmd("User", {
  pattern = "NvimFlattenWillSwallow",
  callback = function() vim.bo.buflisted = false end,
})

--- Opens a terminal in the current window and returns its buffer.
---@return integer
local open_terminal = function()
  vim.cmd.enew()
  vim.fn.jobstart({ "sleep", "1000" }, { term = true })
  return vim.api.nvim_get_current_buf()
end

--- Returns the path of a new file with the given number of lines.
---@param line_count integer
---@return string
local new_file = function(line_count)
  local path = vim.fn.tempname()
  vim.fn.writefile(vim.tbl_map(tostring, vim.fn.range(1, line_count)), path)
  return path
end

--- Launches the files from the current buffer, as `nvim` run in a terminal
--- does, and returns whether the launch has ended.
---@param filepaths string[]
---@return fun(): boolean
local launch = function(filepaths)
  local ended = false
  flatten.launch({
    filepaths = filepaths,
    commands = {},
    cwd = vim.fn.getcwd(),
    on_done = function() ended = true end,
  })
  return function() return ended end
end

---@param has_ended fun(): boolean
local wait_until_ended = function(has_ended)
  if not vim.wait(5000, has_ended, 10) then
    error("timed out waiting for the launch to end", 2)
  end
end

test(
  "closing a launched file brings back its terminal and keeps its buffer",
  function()
    local term = open_terminal()
    local path = new_file(5)
    local has_ended = launch({ path })
    local buf = vim.api.nvim_get_current_buf()
    eq(vim.api.nvim_buf_get_name(buf), path)
    vim.api.nvim_win_set_cursor(0, { 3, 0 })

    vim.cmd.bdelete(buf)
    wait_until_ended(has_ended)
    eq(vim.api.nvim_get_current_buf(), term, "the terminal is back")
    eq(vim.bo[term].buflisted, true, "the terminal is listed again")
    eq(
      vim.api.nvim_buf_get_mark(buf, '"'),
      { 3, 0 },
      "the file's buffer keeps its last cursor position"
    )

    launch({ path })
    eq(vim.api.nvim_get_current_buf(), buf, "a relaunch reuses the buffer")
  end
)

test(
  "closing a file launched from an unrestored terminal leaves it hidden",
  function()
    local term = open_terminal()
    vim.b[term].nvim_flatten_restore = false
    local has_ended = launch({ new_file(1) })

    vim.cmd.bdelete()
    wait_until_ended(has_ended)
    eq(vim.bo[term].buflisted, false)
  end
)

test("closing a launch without files wipes its scratch buffer", function()
  open_terminal()
  local has_ended = launch({})
  local buf = vim.api.nvim_get_current_buf()

  vim.cmd.bdelete(buf)
  wait_until_ended(has_ended)
  eq(vim.api.nvim_buf_is_valid(buf), false)
end)

test("unlisting a launched file doesn't end the launch", function()
  open_terminal()
  local has_ended = launch({ new_file(1) })
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "changed" })

  vim.bo[buf].buflisted = false
  vim.wait(100)
  eq(has_ended(), false, "the launch hasn't ended")
  eq(vim.api.nvim_buf_is_valid(buf), true, "the file's buffer still exists")
  eq(vim.bo[buf].modified, true, "the file's buffer keeps its changes")
end)
