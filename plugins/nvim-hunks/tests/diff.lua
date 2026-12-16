local diff = require("nvim_hunks.diff")
local h = require("nvim_hunks_tests")

diff.load(assert(vim.env.LIBVSCODE_DIFF))

--- Returns the changed texts of some lines, each as its line and its text.
---@param lines string[]
---@param ranges nvim_hunks.Range[]
---@return string[]
local texts = function(lines, ranges)
  return vim.tbl_map(function(range)
    local line = assert(lines[range.line])
    return ("%d:%s"):format(
      range.line,
      line:sub(range.start_col + 1, range.end_col)
    )
  end, ranges)
end

test("reflowing a comment doesn't change its leaders", function()
  local old = {
    "-- Deletes the NAR, unless another one references it or an unclaimed",
    "-- upload points to it. A NAR stays only while it's used.",
  }
  local new = {
    "-- Deletes the NAR, unless another claim keeps it or an unclaimed upload",
    "-- points to it. A NAR stays only while it's used.",
  }
  local hunks = diff.compute(old, new)
  h.eq(#hunks, 1)
  local hunk = assert(hunks[1])
  h.eq(texts(old, hunk.old_changes), { "1:one references" })
  h.eq(texts(new, hunk.new_changes), { "1:claim keeps" })
end)
