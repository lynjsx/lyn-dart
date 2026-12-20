# Editors

`lynd lsp` is a language server for `.lynd` files. Any editor that can start a language server can use it.

| Feature | What it does |
| --- | --- |
| Errors | Mistakes in markup, as you type. Dart errors aren't found: see [below](#errors-in-dart-code) |
| Completion | Annotations, `state`, `context`, `live`, `call`, `navigate`, and the [helper functions](browser-stdlib.md#helper-functions). The same list everywhere; names from your own code aren't in it |
| Hover | A line about each of these |
| Outline | Components and functions of the file |
| Go to definition | Within the same file |

The examples below assume that `lynd` is on your `PATH`.

## VS Code

The folder `editors/vscode` of the repository is an extension with syntax highlighting. Link it into your extensions and restart VS Code:

```bash
ln -s "$PWD/editors/vscode" ~/.vscode/extensions/lyn-dart-vscode
```

It doesn't start the language server. An extension for generic language servers can do that: command `lynd`, argument `lsp`, language `lynd`.

## Debug in VS Code

`lynd new` writes `.vscode/launch.json`, `tasks.json` and `settings.json`. Open the app's folder in VS Code, click left of a line number in a
`.lynd` file to set a breakpoint, open **Run and Debug**, choose an option and press F5:

| Option | Stops in | Port | Starts |
| --- | --- | --- | --- |
| **Lyn: browser only** | Event handlers, the local functions they call, and `call()` callbacks | 8080 | `lynd serve --reuse` (or the one that already runs), then Chrome |

You need Chrome, and `lynd` on your `PATH`; otherwise write its full path in `tasks.json`.

- **Set the breakpoint on a statement** such as `count = count + 1;` in `onClick={() { … }}`. Expressions in markup don't stop.
- **Server code can't have breakpoints in `.lynd` files.** The Dart debugger knows only the `.dart` files that Lyn generates, and Dart has no
  way to connect their lines to another file. Use `print()`, which writes to the terminal of `lynd serve`.
- **One debugger at a time**: if Chrome's DevTools are open too, both VS Code and DevTools stop. Close one of them.
- **`lynd serve` keeps running** after you stop the debugger, so the next start is quick. Close its terminal to stop it.
- **Source maps are for you only**: `lynd serve` sends them only to a browser on the same computer. They name the `.lynd` file on disk and
  contain the code of handlers and local functions, which the browser has anyway. Pages in production have none.

An app without a `.vscode` folder needs these three files. `.vscode/launch.json`:

```json
{
  "version": "0.2.0",
  "configurations": [
    {
      "name": "Lyn: browser only",
      "type": "chrome",
      "request": "launch",
      "url": "http://127.0.0.1:8080",
      "webRoot": "${workspaceFolder}",
      "preLaunchTask": "lynd serve",
      "skipFiles": ["**/_lyn/**"]
    }
  ]
}
```

`.vscode/tasks.json`:

```json
{
  "version": "2.0.0",
  "tasks": [
    {
      "label": "lynd serve",
      "type": "shell",
      "command": "lynd serve --reuse",
      "options": { "cwd": "${workspaceFolder}" },
      "isBackground": true,
      "problemMatcher": {
        "owner": "lyn",
        "pattern": { "regexp": "^(__lyn_none__)(\\d+)(.*)$", "file": 1, "line": 2, "message": 3 },
        "background": {
          "activeOnStart": true,
          "beginsPattern": "^__lyn_none__$",
          "endsPattern": "^Lyn Dart dev server (already )?running at "
        }
      }
    }
  ]
}
```

`.vscode/settings.json` (VS Code otherwise refuses breakpoints in `.lynd` files):

```json
{
  "debug.allowBreakpointsEverywhere": true
}
```

## Neovim

Neovim 0.11 or newer, in `init.lua`:

```lua
vim.filetype.add({ extension = { lynd = 'lynd' } })
vim.lsp.config('lynd', { cmd = { 'lynd', 'lsp' }, filetypes = { 'lynd' }, root_markers = { 'lyn.json' } })
vim.lsp.enable('lynd')
```

For highlighting, borrow Dart's: `vim.treesitter.language.register('dart', 'lynd')`.

## Helix

In `~/.config/helix/languages.toml`:

```toml
[language-server.lynd]
command = "lynd"
args = ["lsp"]

[[language]]
name = "lynd"
scope = "source.lynd"
file-types = ["lynd"]
roots = ["lyn.json"]
language-servers = ["lynd"]
grammar = "dart"
```

## Errors in Dart code

The analyzer doesn't read `.lynd` files, but it reads the code made from them. Run this in a terminal, or as a task of your editor:

```bash
lynd check && dart analyze .lyn-cache/gen/b1
```

Files in `lib/` and `bootstrap.dart` get normal Dart support once the app has a `pubspec.yaml`:
see [Getting Started](getting-started.md#checking-the-code). Keeping larger pieces of Dart there, and markup in `.lynd`, gives you the most
help from the editor.

## Is it running?

```bash
printf 'Content-Length: 58\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' | lynd lsp
# Content-Length: …
#
# {"jsonrpc":"2.0","id":1,"result":{"capabilities":{…},"serverInfo":{"name":"lyn-dart-lsp","version":"0.3.1"}}}
```
