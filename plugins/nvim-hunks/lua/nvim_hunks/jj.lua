local M = {}

local uv = vim.uv

--- Returns a fileset matching exactly the given path, relative to the repo's
--- root.
---@param path string
---@return string
local root_file = function(path)
  return ('root-file:"%s"'):format(path:gsub('[\\"]', "\\%0"))
end

---@param text string
---@return string
local toml_string = function(text)
  return ('"%s"'):format(text:gsub('[\\"]', "\\%0"))
end

---@param root string
---@param args string[]
---@param on_exit fun(result: vim.SystemCompleted)
local run = function(root, args, on_exit)
  local cmd = { "jj", "--color", "never", "--no-pager" }
  vim.list_extend(cmd, args)
  local ok, err = pcall(vim.system, cmd, { cwd = root, text = true }, on_exit)
  if ok then return end
  -- A command that can't start, e.g. for lack of file descriptors, fails like
  -- one exiting with an error.
  vim.schedule(
    function() on_exit({ code = -1, signal = 0, stderr = tostring(err) }) end
  )
end

--- Returns the root of the jj workspace containing the given path.
---@param path string
---@return string?
M.root = function(path)
  local root = vim.fs.root(path, ".jj")
  return root and vim.fs.normalize(root)
end

--- Returns the directory holding the op heads of the repo backing the given
--- workspace. A secondary workspace's `.jj/repo` is a file containing the
--- path of the main workspace's `.jj/repo` directory.
---@param root string
---@return string
M.op_heads_dir = function(root)
  local dot_jj = vim.fs.joinpath(root, ".jj")
  local repo = vim.fs.joinpath(dot_jj, "repo")

  local stat = vim.uv.fs_stat(repo)
  if stat and stat.type == "file" then
    local file = io.open(repo, "r")
    if file then
      local target = vim.trim(file:read("*a"))
      file:close()
      if not vim.startswith(target, "/") then
        target = vim.fs.joinpath(dot_jj, target)
      end
      repo = vim.fs.normalize(target)
    end
  end

  return vim.fs.joinpath(repo, "op_heads", "heads")
end

--- Returns the sorted IDs of the current op heads of the repo backing the
--- given workspace, joined by spaces.
---@param root string
---@return string
M.op_heads = function(root)
  ---@type string[]
  local ids = {}
  local handle = uv.fs_scandir(M.op_heads_dir(root))
  while handle do
    local name = uv.fs_scandir_next(handle)
    if not name then break end
    ids[#ids + 1] = name
  end
  table.sort(ids)
  return table.concat(ids, " ")
end

--- The shell script copying the two sides of a diff, `$1` and `$2`, into the
--- `left` and `right` directories of `$3`.
local copy_sides = 'cp -R "$1" "$3/left" && cp -R "$2" "$3/right"'

---@param path string
---@return string?
local read_file = function(path)
  local target = uv.fs_readlink(path)
  if target then return target end
  local file = io.open(path, "rb")
  if not file then return end
  local text = file:read("*a")
  file:close()
  return text
end

---@class nvim_hunks.Sides
---@field left table<string, string> The texts of the files on the left side, keyed by path.
---@field right table<string, true?> The paths of the files on the right side.

--- Diffs files without snapshotting the working copy, and returns the texts
--- on the diff's left side and the paths on its right side. A diff tool only
--- gets the files that differ, so the files on neither side are the ones the
--- diff doesn't change.
---@param root string
---@param revisions string[] The arguments of `jj diff` picking the diffed revisions.
---@param paths string[] The files' paths relative to the root.
---@param on_done fun(err?: string, sides?: nvim_hunks.Sides)
local diff_sides = function(root, revisions, paths, on_done)
  local tmpdir = uv.os_tmpdir() or "/tmp"
  local dir, mkdtemp_err =
    uv.fs_mkdtemp(vim.fs.joinpath(tmpdir, "nvim-hunks-XXXXXX"))
  if not dir then
    local err = "Couldn't create a temporary directory: " .. mkdtemp_err
    return vim.schedule(function() on_done(err) end)
  end
  local diff_args = vim
    .iter({ copy_sides, "sh", "$left", "$right", dir })
    :map(toml_string)
    :totable()

  local args = { "--ignore-working-copy", "diff" }
  vim.list_extend(args, revisions)
  vim.list_extend(args, {
    "--tool",
    "nvim-hunks",
    "--config",
    'merge-tools.nvim-hunks.program="sh"',
    "--config",
    ('merge-tools.nvim-hunks.diff-args=["-c", %s]'):format(
      table.concat(diff_args, ", ")
    ),
    "--",
  })
  for _, path in ipairs(paths) do
    args[#args + 1] = root_file(path)
  end

  run(root, args, function(result)
    ---@type nvim_hunks.Sides
    local sides = { left = {}, right = {} }
    for _, path in ipairs(paths) do
      sides.left[path] = read_file(vim.fs.joinpath(dir, "left", path))
      if uv.fs_lstat(vim.fs.joinpath(dir, "right", path)) then
        sides.right[path] = true
      end
    end
    vim.fs.rm(dir, { recursive = true, force = true })
    if result.code ~= 0 then return on_done(vim.trim(result.stderr or "")) end
    on_done(nil, sides)
  end)
end

--- Reads files' contents in the working-copy commit's parents, merged like
--- `jj diff` merges them, without snapshotting the working copy. The texts
--- are keyed by path, and miss the files that don't exist in the parents.
---@param root string
---@param paths string[] The files' paths relative to the root.
---@param on_done fun(err?: string, texts?: table<string, string?>)
M.parent_files = function(root, paths, on_done)
  diff_sides(root, { "--revisions", "@" }, paths, function(err, sides)
    if err then return on_done(err) end
    sides = assert(sides)
    local texts = sides.left
    local unchanged = vim.tbl_filter(
      function(path) return not texts[path] and not sides.right[path] end,
      paths
    )
    if #unchanged == 0 then return on_done(nil, texts) end

    -- A file the working-copy commit doesn't change is the same in it. The
    -- root commit has no files, so the diff from the working-copy commit to
    -- it has all of the working-copy commit's files on the left.
    local revisions = { "--from", "@", "--to", "root()" }
    diff_sides(root, revisions, unchanged, function(at_err, at_sides)
      if at_err then return on_done(at_err) end
      for path, text in pairs(assert(at_sides).left) do
        texts[path] = text
      end
      on_done(nil, texts)
    end)
  end)
end

--- Reads a file's contents in the working-copy commit's parents, merged like
--- `jj diff` merges them, without snapshotting the working copy. The callback
--- gets no text and no error when the file doesn't exist in the parents.
---@param root string
---@param path string The file's path relative to the root.
---@param on_done fun(err?: string, text?: string)
M.parent_file = function(root, path, on_done)
  M.parent_files(root, { path }, function(err, texts)
    if err then return on_done(err) end
    on_done(nil, assert(texts)[path])
  end)
end

---@class nvim_hunks.Target
---@field change_id string
---@field label string The change ID's shortest prefix and the description's first line.

--- Returns the revisions in a revset, without snapshotting the working copy.
---@param root string
---@param revset string
---@param on_done fun(err?: string, targets?: nvim_hunks.Target[])
M.resolve = function(root, revset, on_done)
  local args = {
    "--ignore-working-copy",
    "log",
    "--no-graph",
    "--revisions",
    revset,
    "--template",
    table.concat({
      "change_id",
      '"\\t"',
      "change_id.shortest(8)",
      '" "',
      'coalesce(description.first_line(), "(no description set)")',
      '"\\n"',
    }, " ++ "),
  }

  run(root, args, function(result)
    if result.code ~= 0 then return on_done(vim.trim(result.stderr or "")) end
    ---@type nvim_hunks.Target[]
    local targets = {}
    for line in (result.stdout or ""):gmatch("[^\n]+") do
      local change_id, label = line:match("^(%S+)\t(.*)$")
      if change_id and label then
        targets[#targets + 1] = { change_id = change_id, label = label }
      end
    end
    on_done(nil, targets)
  end)
end

---@class nvim_hunks.Id
---@field prefix string The shortest prefix identifying the revision.
---@field rest string The rest of the first 8 characters.

---@class nvim_hunks.Revision
---@field change_id nvim_hunks.Id
---@field commit_id nvim_hunks.Id
---@field bookmarks string[]
---@field description string The first line of the description.

--- Describes a single revision, without snapshotting the working copy.
---@param root string
---@param rev string
---@param on_done fun(err?: string, revision?: nvim_hunks.Revision)
M.describe = function(root, rev, on_done)
  local args = {
    "--ignore-working-copy",
    "log",
    "--no-graph",
    "--revisions",
    rev,
    "--template",
    table.concat({
      "change_id.shortest(8).prefix()",
      "change_id.shortest(8).rest()",
      "commit_id.shortest(8).prefix()",
      "commit_id.shortest(8).rest()",
      'bookmarks.join(" ")',
      "description.first_line()",
    }, ' ++ "\\t" ++ '),
  }

  run(root, args, function(result)
    if result.code ~= 0 then return on_done(vim.trim(result.stderr or "")) end
    local fields = vim.split(result.stdout or "", "\t", { plain = true })
    on_done(nil, {
      change_id = { prefix = fields[1] or "", rest = fields[2] or "" },
      commit_id = { prefix = fields[3] or "", rest = fields[4] or "" },
      bookmarks = vim.split(fields[5] or "", " ", { trimempty = true }),
      description = vim.trim(fields[6] or ""),
    })
  end)
end

--- Returns the outcome of a command that only reports errors.
---@param on_done fun(err?: string)
---@return fun(result: vim.SystemCompleted)
local on_success = function(on_done)
  return function(result)
    if result.code == 0 then
      on_done()
    else
      on_done(vim.trim(result.stderr or ""))
    end
  end
end

--- Writes a text to a temporary file, and returns the arguments of a jj
--- command with a diff editor that gives a file of its right side that text,
--- and the temporary file's path.
---@param path string The file's path relative to the root.
---@param text string
---@return string[] args
---@return string text_path
local text_editor_args = function(path, text)
  local text_path = vim.fn.tempname()
  local file = assert(io.open(text_path, "wb"))
  file:write(text)
  file:close()

  return {
    "--tool",
    "nvim-hunks",
    "--config",
    'merge-tools.nvim-hunks.program="cp"',
    "--config",
    ("merge-tools.nvim-hunks.edit-args=[%s, %s]"):format(
      toml_string(text_path),
      toml_string("$right/" .. path)
    ),
  },
    text_path
end

--- Moves part of the working-copy commit's changes to a file into another
--- revision. The part moved is what turns the file's contents in the
--- working-copy commit's merged parents into the given text. The changes to the
--- other given paths are moved in full, e.g. the deletion of a renamed
--- file's old path. The working-copy commit stays, with its description, even
--- once it's left without changes.
---@param root string
---@param into string
---@param path string The file's path relative to the root.
---@param text string
---@param other_paths string[]
---@param on_done fun(err?: string)
M.squash_file = function(root, into, path, text, other_paths, on_done)
  local editor_args, text_path = text_editor_args(path, text)
  local args = {
    "squash",
    "--from",
    "@",
    "--into",
    into,
    "--use-destination-message",
    "--keep-emptied",
  }
  vim.list_extend(args, editor_args)
  vim.list_extend(args, { "--", root_file(path) })
  for _, other_path in ipairs(other_paths) do
    args[#args + 1] = root_file(other_path)
  end

  run(root, args, function(result)
    os.remove(text_path)
    on_success(on_done)(result)
  end)
end

--- Restores part of the working-copy commit's changes to a file from its
--- parents, which leaves the file with the given text.
---@param root string
---@param path string The file's path relative to the root.
---@param text string
---@param on_done fun(err?: string)
M.restore_file = function(root, path, text, on_done)
  local editor_args, text_path = text_editor_args(path, text)
  local args = vim.list_extend({ "restore" }, editor_args)
  vim.list_extend(args, { "--", root_file(path) })

  run(root, args, function(result)
    os.remove(text_path)
    on_success(on_done)(result)
  end)
end

--- Restores the given files of the working-copy commit from its parents,
--- which undoes all of their changes.
---@param root string
---@param paths string[] The files' paths relative to the root.
---@param on_done fun(err?: string)
M.restore_paths = function(root, paths, on_done)
  local args = { "restore", "--" }
  for _, path in ipairs(paths) do
    args[#args + 1] = root_file(path)
  end
  run(root, args, on_success(on_done))
end

--- Moves all of the working-copy commit's changes to the given files into
--- another revision. The working-copy commit stays, with its description, even
--- once it's left without changes.
---@param root string
---@param into string
---@param paths string[] The files' paths relative to the root.
---@param on_done fun(err?: string)
M.squash_paths = function(root, into, paths, on_done)
  local args = {
    "squash",
    "--from",
    "@",
    "--into",
    into,
    "--use-destination-message",
    "--keep-emptied",
    "--",
  }
  for _, path in ipairs(paths) do
    args[#args + 1] = root_file(path)
  end
  run(root, args, on_success(on_done))
end

---@alias nvim_hunks.Status "added"|"removed"|"modified"|"renamed"|"copied"

---@class nvim_hunks.ChangedFile
---@field status nvim_hunks.Status
---@field source string The file's path in the working-copy commit's parents, relative to the root.
---@field target string The file's path in the working-copy commit, relative to the root.

--- Returns the files changed by the working-copy commit, after snapshotting
--- the working copy.
---@param root string
---@param on_done fun(err?: string, files?: nvim_hunks.ChangedFile[])
M.changed_files = function(root, on_done)
  local args = {
    "diff",
    "--revisions",
    "@",
    "--template",
    'status ++ "\t" ++ source.path() ++ "\t" ++ target.path() ++ "\n"',
  }

  run(root, args, function(result)
    if result.code ~= 0 then return on_done(vim.trim(result.stderr or "")) end

    ---@type nvim_hunks.ChangedFile[]
    local files = {}
    for line in (result.stdout or ""):gmatch("[^\n]+") do
      local status, source, target = line:match("^([^\t]+)\t([^\t]+)\t(.+)$")
      if status and source and target then
        files[#files + 1] = {
          status = status --[[@as nvim_hunks.Status]],
          source = source,
          target = target,
        }
      end
    end
    on_done(nil, files)
  end)
end

return M
