return {
  -- We use a function for cmd because Neovim checks command arrays against its
  -- own PATH before calling vim.system. Otherwise, if vtsls is only in the dev
  -- shell, Neovim skips it before nvim-direnv can supply the dev shell's PATH.
  cmd = function(dispatchers, config)
    return vim.lsp.rpc.start({ "vtsls", "--stdio" }, dispatchers, {
      cwd = config.cmd_cwd or config.root_dir,
      env = config.cmd_env,
      detached = config.detached,
    })
  end,
}
