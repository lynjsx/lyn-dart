# Hot Reloading

`lynd serve` watches your app. Save a file, and after a second or two the app runs again with the change and the open pages show it: they keep
their state, the values of `context()` and the scroll position.

| Change | What happens |
| --- | --- |
| `.lynd` and [`.ldart`](project-structure.md#file-extensions) files, Dart files in `app/`, `lib/` and the migrations folder, the bootstrap file, `lyn.json`, `.env` | The app is compiled and started again, and open pages are updated in place |
| Stylesheets in `public/` | Only the stylesheets are loaded again |
| Other files in `public/` | Served at once. Reload the page |

```text
$ lynd serve
Lyn Dart dev server running at http://127.0.0.1:8080
  Lyn Studio:    http://127.0.0.1:8080/_lyn/studio
[HMR] The app was compiled again and now runs.
```

The app starts afresh each time: the bootstrap file runs again, and what was only in memory is gone, such as the memory cache, live events, rate
limits and a `sqlite::memory:` database. Timers of the old app stop. **Sessions are kept** in `.lyn-cache/sessions`, so you stay signed in, also
when you restart `lynd serve`; values that aren't JSON are lost.

An island keeps its state when the new page has the same component at the same place, and the value has the same kind (a list stays a list).

## Errors

A change with an error doesn't replace the running app. The page shows the message over its content, and the terminal has it too, with the line
in your file:

```text
/app/ui/pages/index.lynd:4:1: A value of type 'String' can't be assigned to a variable of type 'int'.
[HMR] The change has an error. The app before it goes on.
```

Save the fix, and the message goes away. Server functions and endpoints still answer from the app before the change.

When the app has an error at the start, `lynd serve` prints it and ends with status 1.

An exception while a page renders is shown as a page with the message, the lines of your file and the stack trace. Only a browser on your own
computer gets it: a visitor in your network (`--host 0.0.0.0`) or through a tunnel sees `Something went wrong`, and the terminal has the
details. Passwords in the message are hidden from everybody.

## In the browser

Pages listen to `/_lyn/hmr`, a stream of server-sent events, or ask it twice a second when a proxy in between doesn't pass streams on.
`__lyn.hmrMode()` in the console says `push` or `poll`. After an update, `document` gets the event `lyn:hot`.

The address answers [this computer only](studio.md#who-can-open-it), also through tunnels and proxies. With `APP_ENV=production` nothing is watched, and it is a 404. An app that listens by itself
([Building](building-and-deploying.md)) can call `app.hot()` in development, which updates stylesheets; its code changes only when you start it
again.
