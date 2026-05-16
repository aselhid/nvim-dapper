-- Minimal Neovim init for running tests with plenary.nvim.
-- Usage:
--   nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/session/"

vim.opt.runtimepath:append(vim.fn.getcwd())
vim.opt.runtimepath:append(vim.fn.expand("~/.local/share/nvim/lazy/plenary.nvim"))
vim.opt.runtimepath:append(vim.fn.expand("~/.local/share/nvim/lazy/nvim-dap"))

-- Also support neodev / packpath-based installs.
vim.opt.runtimepath:append(vim.fn.expand("~/.local/share/nvim/site/pack/packer/start/plenary.nvim"))
vim.opt.runtimepath:append(vim.fn.expand("~/.local/share/nvim/site/pack/packer/start/nvim-dap"))

-- Add project root to Lua path so `require("tests.session.mock_adapter")` works.
package.path = vim.fn.getcwd() .. "/tests/?.lua;"
             .. vim.fn.getcwd() .. "/tests/?/init.lua;"
             .. package.path
