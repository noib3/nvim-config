return {
  -- We pass the project root as cwd because nvim-direnv uses it to find the
  -- project's .envrc. The default Svelte launcher omits cwd, so Neovim wouldn't
  -- find svelteserver if it's only in the dev shell.
  cmd = function(dispatchers, config)
    return vim.lsp.rpc.start({ "svelteserver", "--stdio" }, dispatchers, {
      cwd = config.cmd_cwd or config.root_dir,
      env = config.cmd_env,
      detached = config.detached,
    })
  end,
}
