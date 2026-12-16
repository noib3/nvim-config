-- Offers code actions to #[expect(..)] or #[allow(..)] the clippy and rustc
-- lints reported on the cursor's line.

--- Maps tree-sitter statement types to their names in code action titles.
local statement_names = {
  enum_variant = "variant",
  expression_statement = "statement",
  field_declaration = "field",
  let_declaration = "statement",
  match_arm = "match arm",
}

--- Maps tree-sitter item types to their names in code action titles.
local item_names = {
  associated_type = "type",
  const_item = "constant",
  enum_item = "enum",
  function_item = "function",
  function_signature_item = "function",
  impl_item = "impl",
  macro_definition = "macro",
  mod_item = "module",
  static_item = "static",
  struct_item = "struct",
  trait_item = "trait",
  type_item = "type alias",
  union_item = "union",
}

--- The prefixes of lint names, by diagnostic source.
local lint_prefixes = { clippy = "clippy::", rustc = "" }

---@class rust_lint_attributes.Target
---@field node TSNode
---@field name string The node's name in action titles.

--- Returns the name of the lint a diagnostic reports (e.g. `clippy::len_zero`).
---@param diagnostic vim.Diagnostic
---@return string?
local lint_of = function(diagnostic)
  local code = diagnostic.code
  -- Only lowercase codes name lints. Errors have codes like `E0308`.
  if type(code) ~= "string" or not code:match("^[%l_][%l%d_]*$") then
    return nil
  end
  -- Unfulfilled expectations get no actions. Expecting one would hide a stale
  -- attribute instead of removing it.
  if code == "unfulfilled_lint_expectations" then return nil end
  local prefix = lint_prefixes[diagnostic.source or ""]
  return prefix and prefix .. code
end

--- Returns the innermost statement and the innermost item around a diagnostic's
--- start.
---@param parser vim.treesitter.LanguageTree
---@param diagnostic vim.Diagnostic
---@return rust_lint_attributes.Target[]
local targets_of = function(parser, diagnostic)
  local row = diagnostic.lnum --[[@as integer]]
  local col = diagnostic.col
  local node = parser:named_node_for_range(
    { row, col, row, col },
    { ignore_injections = true }
  )
  ---@type rust_lint_attributes.Target[]
  local targets = {}
  while node do
    local type = node:type()
    if item_names[type] then
      targets[#targets + 1] = { node = node, name = item_names[type] }
      break
    end
    if statement_names[type] and #targets == 0 then
      targets[1] = { node = node, name = statement_names[type] }
    end
    node = node:parent()
  end
  return targets
end

--- Returns the edit that puts an attribute on a node. The attribute goes on a
--- new line above the node. A node with code before it on its line (like the
--- `let` in `|| { let x = 1; }`) gets the attribute inline, just before the
--- node.
---@param bufnr integer
---@param node TSNode
---@param attribute string
---@return lsp.TextEdit
local attribute_edit = function(bufnr, node, attribute)
  local row, col = node:start()
  local line = assert(vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1])
  local indent = line:match("^%s*")
  if col == #indent then
    local start = { line = row, character = 0 }
    return {
      range = { start = start, ["end"] = start },
      newText = indent .. attribute .. "\n",
    }
  end
  local start = { line = row, character = col }
  return {
    range = { start = start, ["end"] = start },
    newText = attribute .. " ",
  }
end

local handlers = {}

handlers.initialize = function(_, callback)
  callback(nil, {
    capabilities = {
      codeActionProvider = { codeActionKinds = { "quickfix" } },
      positionEncoding = "utf-8",
    },
  })
end

handlers.shutdown = function(_, callback) callback(nil, nil) end

---@param params lsp.CodeActionParams
---@param callback fun(err: any, result: lsp.CodeAction[])
handlers["textDocument/codeAction"] = function(params, callback)
  local uri = params.textDocument.uri
  local bufnr = vim.uri.to_buf(uri)
  local parser = vim.treesitter.get_parser(bufnr, "rust", { error = false })
  if not parser then return callback(nil, {}) end
  parser:parse()

  local first_line = params.range.start.line
  local last_line = params.range["end"].line
  ---@type lsp.CodeAction[]
  local actions = {}
  ---@type table<string, true?>
  local seen = {}
  for _, diagnostic in ipairs(vim.diagnostic.get(bufnr)) do
    local lint = lint_of(diagnostic)
    if
      lint
      and diagnostic.lnum <= last_line
      and (diagnostic.end_lnum or diagnostic.lnum) >= first_line
    then
      for _, target in ipairs(targets_of(parser, diagnostic)) do
        local key = ("%s %s"):format(lint, target.node:id())
        if not seen[key] then
          seen[key] = true
          for _, kind in ipairs({ "expect", "allow" }) do
            local attribute = ("#[%s(%s)]"):format(kind, lint)
            actions[#actions + 1] = {
              title = ("%s `%s` on the %s"):format(
                kind == "expect" and "Expect" or "Allow",
                lint,
                target.name
              ),
              kind = "quickfix",
              edit = {
                changes = {
                  [uri] = { attribute_edit(bufnr, target.node, attribute) },
                },
              },
            }
          end
        end
      end
    end
  end
  callback(nil, actions)
end

---@type vim.lsp.Config
return {
  filetypes = { "rust" },
  cmd = function()
    local next_request_id = 0

    -- `cmd` is typed as returning a full `vim.lsp.rpc.Client`, but Neovim only
    -- calls these four methods.
    ---@diagnostic disable-next-line: return-type-mismatch
    return {
      request = function(method, params, callback, notify_reply_callback)
        local request_id = next_request_id
        next_request_id = next_request_id + 1
        if handlers[method] then handlers[method](params, callback) end
        if notify_reply_callback then notify_reply_callback(request_id) end
        return true, request_id
      end,
      notify = function() return true end,
      is_closing = function() return false end,
      terminate = function() end,
    }
  end,
}
