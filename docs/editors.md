# Editors

`lynd lsp` is a language server for `.lynd` files. Any editor that can start a language server can use it.

| Feature | What it does |
| --- | --- |
| Errors | Mistakes in markup, as you type; then the Dart analyzer's errors and warnings in the server code: see [below](#errors-in-dart-code) |
| Completion | Annotations, `state`, `context`, `live`, `call`, `navigate`, and the [helper functions](browser-stdlib.md#helper-functions). The same list everywhere; names from your own code aren't in it |
| Hover | A line about each of these |
| Outline | Components and functions of the file |
| Go to definition | Within the same file |

The examples below assume that `lynd` is on your `PATH`.

## VS Code

The Lyn extension colours `.lynd`, suggests names, jumps to definitions and shows this language server's errors. It covers
every Lyn language and works in VS Code, Cursor, Windsurf and VSCodium. Download the `.vsix` of its latest `vscode-v…` release
from [lynjsx/lyn-editors](https://github.com/lynjsx/lyn-editors/releases?q=vscode-v&expanded=true) and run "Extensions:
Install from VSIX". Plugins for the other editors are in the same repository.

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

The analyzer doesn't read `.lynd` files, but it reads the code made from them. When Lyn's compiler has nothing against the
file, the language server compiles it with the rest of the app (this file with the text in the editor, saved or not; the
other files as they are on disk) and runs
`dart analyze` on what the file became. Names that aren't declared, syntax errors such as a `+` with nothing after it,
and type errors then show at their lines of the `.lynd` file: errors as errors, warnings as warnings. That takes about
half a second, after you stop typing. Without a `dart` program (the one that runs `lynd`, or one on the `PATH`) only Lyn's
own checks are made. When you close a file, what was shown for it goes.

Code that runs in the browser (event handlers) becomes JavaScript, so the analyzer doesn't see it. To check the whole app
at once, run this in a terminal, or as a task of your editor:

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
# {"jsonrpc":"2.0","id":1,"result":{"capabilities":{…},"serverInfo":{"name":"lyn-dart-lsp","version":"0.5.1"}}}
```
