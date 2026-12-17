# UI Components

Lyn Dart comes with four components. `lynd ui:add` copies one into your app, where it is yours to change:

```bash
lynd ui:add Pagination
# Installed UI component -> /app/ui/components/Pagination.lynd
```

| Component | What it is | In 0.8.1 |
| --- | --- | --- |
| `Pagination` | Previous and next, with a page number | Works |
| `CrudPanel` | A list with search, add, edit and delete | Works |
| `DataTable` | A table with search, sorting, selection and pages | Needs [one change](#fixing-datatable) before the app compiles |
| `VirtualList` | A long list that renders only the visible rows | Needs [three changes](#fixing-virtuallist) |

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

### Fixing DataTable

As it comes, the app doesn't compile any more: `The argument type 'num' can't be assigned to the parameter type 'int'`. Change this line in
`ui/components/DataTable.lynd`:

```text
final visible = slice(sorted, offset, offset + pageSize);
final visible = slice(sorted, toInt(offset), toInt(offset + pageSize));
```

## VirtualList

```text
<VirtualList items={rows()} labelKey="name" rowHeight={40} height={360} />
```

`overscan` (4) is the number of rows rendered above and below the visible ones. Every row has the same height, and all items are sent to the
browser.

### Fixing VirtualList

In `ui/components/VirtualList.lynd`:

1. `slice(items, startIdx, endIdx)` becomes `slice(items, toInt(startIdx), toInt(endIdx))`.
2. The line of `endIdx` becomes
   `final endIdx = min(size(items), startIdx + ceil(height / rowHeight) + overscan * 2);`.
3. The four `style="…${…}…"` become `style={"…${…}…"}`: text in plain quotes isn't interpolated.

## A CRUD page

```bash
lynd ui:add DataTable            # and fix it, as above
lynd ui:crud Product name,price
# Generated CRUD page -> /app/ui/pages/product.lynd
```

This writes a page `/product` with a table and an input. In 0.8.1 the Create button adds a row that the table doesn't show, because the
table's rows don't change after rendering. Treat the page as a first sketch; `CrudPanel` is closer to a working list.

## Sharing components

A bundle is a JSON file with one component:

```bash
lynd ui:export ui/components/Price.lynd > price.json
lynd ui:install price.json
# Installed bundle -> /app/ui/components/Price.lynd
```

```json
{
  "format": "lyn-dart-ui-bundle/v1",
  "name": "Price",
  "fileName": "Price.lynd",
  "source": "LynNode Price(...) ..."
}
```

`ui:install` replaces a file of the same name without asking. A component runs on your server: read a bundle's source before you install it.

| Command | |
| --- | --- |
| `lynd ui:list` | The four components |
| `lynd ui:add <Name> [--dir DIR] [--force]` | Copy one. `--force` replaces yours |
| `lynd ui:crud <Name> [fields] [--dir DIR]` | Write a page |
| `lynd ui:export <file>`, `lynd ui:install <bundle> [--dir DIR]` | |
