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
# {"jsonrpc":"2.0","id":1,"result":{"capabilities":{…},"serverInfo":{"name":"lyn-dart-lsp","version":"0.2.1"}}}
```
