# Hot Reloading

`lynd serve` watches the `.lynd` files under `ui/`. When one changes, it compiles the app again and puts the new version in place,
usually within a second or two. Then reload the page in the browser.

```text
$ lynd serve
Lyn Dart dev server running at http://127.0.0.1:8080
  Lyn Studio:    http://127.0.0.1:8080/_lyn/studio
[HMR] Recompiled and hot-swapped worker isolate.
```

## What to expect in 0.8.1

| Change | What happens |
| --- | --- |
| A `.lynd` file | The server uses it after a moment. **The open page doesn't update by itself**: reload it |
| `bootstrap.dart`, or a file in `lib/` | Nothing. Restart `lynd serve` (or save a `.lynd` file, which loads them too) |
| `lyn.json`, `.env` | Restart |
| A file in `public/` | Served at once. Reload the page |

Each reload starts the app afresh: the bootstrap file runs again, and what was in memory is gone. That includes **sessions (you are signed
out)**, the memory cache, waiting jobs, live events, rate limits and a `sqlite::memory:` database. Timers of the old version stop.

The browser script for updating in place, with state kept, is on the page, but it waits for a stream of changes that `lynd serve` doesn't
send.

## Errors

While a file has an error, the last version that worked stays up. Which message you get depends on the error:

| Error | What you see |
| --- | --- |
| A Dart error, such as a wrong type | `[HMR] Compile error: …` in the terminal, with the line of the generated file |
| An error in markup | Only `[HMR] Recompiled and hot-swapped worker isolate.`, as if it had worked. If a change doesn't show up, run `lynd check` |
| An exception while a page renders | A 500 page in the browser with the message and the stack trace |

For the line in your file, open the generated file that the message names. It is in `.lyn-cache/gen/`, its first line names the `.lynd`
file, and the code is nearly the same as yours.

When the app has an error at the start, `lynd serve` prints it and doesn't open the port. For a Dart error it doesn't exit either: stop it
with Ctrl+C.

## In production

With `APP_ENV=production` nothing is watched, and `/_lyn/hmr` is a 404.
