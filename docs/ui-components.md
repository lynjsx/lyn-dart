# UI Components

Lyn Dart comes with four components. `lynd ui:add` copies one into your app, where it is yours to change:

```bash
lynd ui:add Pagination
# Installed UI component -> /app/ui/components/Pagination.lynd
```

| Component | What it is |
| --- | --- |
| `Pagination` | Previous and next, with a page number |
| `CrudPanel` | A list with search, add, edit and delete |
| `DataTable` | A table with search, sorting, selection and pages |
| `VirtualList` | A long list that renders only the visible rows |

They are ordinary components with inline styles, without other files. Read the source for details.

## CrudPanel

```dart
// ui/pages/team.lynd
List<Dict> members() => [
      {'id': 1, 'name': 'Ada'},
      {'id': 2, 'name': 'Grace'},
    ];

LynNode Team() {
  return (<main><CrudPanel title="Team" namePlaceholder="New member" initialRows={members()} /></main>);
}
```

| Attribute | Default |
| --- | --- |
| `initialRows` | `[]`. Maps with `id` and `name` |
| `title` | `'Items'` |
| `namePlaceholder` | `'Item name...'` |

It changes the list in the browser only. To save, call your server functions in its handlers: the one of the Add button, for example, becomes

```text
onClick={() {
  final clean = trim(draft);
  if (size(clean) > 0) {
    final row = addMember(clean);
    rows = concat(rows, row);
    draft = '';
  }
}}
```

## Pagination

```text
<Pagination total={120} perPage={10} initialPage={1} />
```

It keeps the page number to itself, so it is a starting point to copy from rather than a part to plug in: a component can't tell its parent
about a change. Replace its `state(...)` by `context('page', 1)` and read the same key where the rows are.

## DataTable

```text
<DataTable
  title="People"
  rows={people()}
  columns={[{'key': 'name', 'label': 'Name'}, {'key': 'age', 'label': 'Age'}]}
  perPage={10}
/>
```

| Attribute | Default |
| --- | --- |
| `rows` | `[]`. Maps; each needs an `id` |
| `columns` | `[]`. Maps with `key` and `label` |
| `perPage` | `15`. The list offers 10, 15, 25 and 50 |
| `title`, `searchPlaceholder` | `''`, `'Search...'` |

All rows are sent to the browser, which searches, sorts and pages through them. That is fine for some thousands of small rows. Send only the
columns you show, and not a whole `users` row.

Rows are props, so they stay as they were when the page was rendered.

## VirtualList

```text
<VirtualList items={rows()} labelKey="name" rowHeight={40} height={360} />
```

`overscan` (4) is the number of rows rendered above and below the visible ones. Every row has the same height, and all items are sent to the
browser.

## A CRUD page

```bash
lynd ui:crud Product name,price
# Generated CRUD page -> /app/ui/pages/product.lynd
```

This writes a page `/product` with a form and a table: add, edit and delete rows with the fields you name. The rows are only in the page, so it is
a draft to look at.

For a page that keeps its rows in the database, with the migration, use [`lynd make:crud`](cli.md#a-page-for-a-table).

## Components from a repository

[Studio](studio.md)'s tab *UI & Generator* lists the components of a repository on GitHub, [`lynjsx/dart-components`](https://github.com/lynjsx/dart-components)
unless you name another one, with their source, documents and a demo. **Install** puts one into your components folder.

- What you install is the commit you looked at, not whatever the branch has by then. `lyn-ui.lock.json` keeps the repository, the commit and a SHA-256 of
  each. Commit that file.
- It is installed only if your app compiles with it, and an existing file is kept unless you say otherwise.
- The demo is other people's code. It may import only `dart:async`, `dart:collection`, `dart:convert`, `dart:math` and what renders markup, which is checked before it is
  compiled. It is compiled and runs in processes of their own, without your `.env`, in the system's sandbox: no connections, no files but its own and Dart's,
  and nothing to write to while it runs. After 10 seconds, 5 MB of output or 256 MB of memory it is stopped. The frame it is shown in can't reach Studio.
- The sandbox is `sandbox-exec` on macOS and [bubblewrap](https://github.com/containers/bubblewrap) (`/usr/bin/bwrap`, package `bubblewrap`) on Linux. **Without one no demo runs**, on Windows never, and
  Studio says why; you can still read the sources and install. Ubuntu 24.04 also keeps ordinary users from the namespaces that bubblewrap needs, until
  `kernel.apparmor_restrict_unprivileged_userns` is 0. On macOS a demo could still see the names and sizes of files, and which programs run; on Linux it can't.
- A component runs on your server with all rights of your app. Read its source before you install it.

## Sharing components

A bundle is a JSON file with one component:

```bash
lynd ui:export ui/components/Price.lynd > price.json
lynd ui:install price.json
# Installed bundle -> /app/ui/components/Price.lynd
```

```json
{
  "schema": "lyn-ui/v1",
  "name": "Price",
  "version": "1.0.0",
  "components": ["Price"],
  "source": "LynNode Price(...) ..."
}
```

`requires` names other components and functions of your app that it uses. `ui:install` checks that your app compiles with it, and keeps a file that
is there unless you add `--force`. Read a bundle's source before you install it.

| Command | |
| --- | --- |
| `lynd ui:list` | The four components |
| `lynd ui:add <Name> [--dir DIR] [--force]` | Copy one. `--force` replaces yours |
| `lynd ui:crud <Name> [fields] [--dir DIR] [--force]` | Write a page |
| `lynd ui:export <file>`, `lynd ui:install <bundle> [--dir DIR] [--force]` | |
