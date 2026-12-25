# ate-import.nvim

A lightweight, minimal import & dependency radar sidebar for Neovim, built for **Atevim**.

- **Two-panel vertical split** (`IMPORTS` in red, `USED BY` in green)
- **Multi-language scanning**: Lua, JS/TS (JSX/TSX), Python, and C/C++
- **Quick navigation**: press `Enter` on any local file to jump straight to it
- **Windows-safe path matching**: prevents self-referencing in `USED BY`
- **Safe window lifecycle**: `winfixbuf` protection and clean close handling with `bufferline.nvim`

## Installation (lazy.nvim)

```lua
{
  "Noj1x/ate-import.nvim",
  cmd = "AteRadar",
  keys = {
    { "<leader>r", "<cmd>AteRadar<cr>", desc = "Toggle AteRadar" },
  },
  opts = {
    width = 38,
    ignore_dirs = { ".git", "node_modules", "dist", "build", ".next" },
  },
}
```


##Usage##:
1> :AteRadar or <leader>r: Toggle the dependency sidebar

2> Enter: Jump to the selected file in the code window

3> q: Close both radar panels

##License##

MIT
