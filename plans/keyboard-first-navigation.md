# Keyboard-first navigation (native macOS)

## Goal

Make the native app usable without the mouse: Vim-like movement (HJKL and arrows), Enter copies the password,
details open in a separate window, and every action has a configurable shortcut.

## Decisions (YG, 2026-12-08)

| # | Topic | Decision |
|---|---|---|
| 1 | Search shortcut | `Cmd+F` (as today) and `/` focus search |
| 2 | Leaving search | `Enter` in search moves focus to the first matching item; `Esc` / `↓` also return to the list |
| 3 | Arrows vs HJKL | Both always active |
| 4 | Groups → items | `Enter`, `l`, `→` |
| 5 | Enter on an item | Copies the password (replaces "open detail") |
| 6 | Item actions | `e` edit, `dd` trash, `t` copy code, `y` copy URL, `a` new item — all configurable |
| 7 | Detail window | One at a time; follows the list selection; owns keys while frontmost; `Esc` closes and returns to the list |
| 8 | Detail window form | Independent window (not a sheet or attached panel) |
| 9 | Extra Vim motions | `gg` / `G` only |
| 10 | Group add/rename/delete by key | Next scope; mouse for now |
| 11 | Mouse | Kept; double-click an item copies the password |
| 12 | Global shortcut | Unchanged: brings the app forward with the previous item still selected (so `Enter` copies it again) |
| 13 | Configurable range | Every action is rebindable; arrows and `Esc` are fixed |

## Detail decisions (YG, 2026-12-08)

| # | Topic | Decision |
|---|---|---|
| N1 | Group cursor | Moving the cursor in groups filters items immediately |
| N2 | Key matching | Physical key position (works with the Korean input source) |
| N3 | Reveal password in detail window | `Space` |
| N4 | Cursor after unlock | Restore the pre-lock cursor (pane, group, item) per vault, in memory for the app session; first item if it no longer exists |
| N5 | `dd` | Keeps the trash confirmation (`Enter` confirm, `Esc` cancel) |
| N6 | Rebindable range | `/` is rebindable; `Cmd+F` and other menu shortcuts stay fixed |
| N7 | Unbinding | Not allowed; reset to defaults only |
| N8 | Sequence timeout (`dd`, `gg`) | 0.8 s, no pending indicator |
| N9 | Copy with no value | Clipboard untouched, "no value" toast |
| N10 | Trashing the shown item | Cursor and detail window move to the next item |
| N11 | `e` from the detail window | Edit sheet on the main window; detail window refreshes after save |
| N12 | Minimize after copy | Password copy (`Enter`) only, as today |
| N13 | Conflicts | Only within the same context; fixed keys and menu shortcuts always conflict |
| N14 | Detail window level | Normal window, remembers position and size |
| N15 | `Enter` with zero search results | Stay in search |

## Default keymap

| Context | Key | Action |
|---|---|---|
| Groups | `j`/`↓`, `k`/`↑` | Move |
| Groups | `Enter`, `l`, `→` | Focus items |
| Items | `j`/`↓`, `k`/`↑` | Move |
| Items | `gg` / `G` | First / last item |
| Items | `h`, `←` | Focus groups |
| Items | `Enter` | Copy password |
| Items | `Ctrl+Enter` | Copy username |
| Items | `Cmd+Enter` | Open detail window |
| Items | `e` / `dd` / `t` / `y` / `a` | Edit / trash / copy code / copy URL / new item |
| Anywhere in main window | `/`, `Cmd+F` | Focus search |
| Search | `Enter`, `↓` | Focus first matching item |
| Search | `Esc` | Back to items |
| Detail window | `j`/`↓`, `k`/`↑` | Move between rows |
| Detail window | `Enter` | Copy the focused row |
| Detail window | `Esc` | Close, return to items |

While the search field (or any text field/sheet) has focus, letter keys are typed, never treated as commands.

## Steps

1. **Keymap module** — new `AnahtarKeymap` target: `KeyAction`, `KeyBinding` (key + modifiers, including two-key
   sequences like `dd`/`gg`), defaults, UserDefaults persistence, event matching, conflict detection. Harness covers
   defaults, round-trip, conflicts, arrow+HJKL dual matching and sequences. No UI change.
2. **Focus model and router** — one focus state (`groups | items | search | detail`) and one window-level key
   router replacing the per-view `KeyEventMonitorView`s. Text input passes through untouched.
3. **Navigation and copy flows** — keymap above for groups, items and search; copies reuse the owned-clipboard clear
   and minimize-after-copy setting; toast feedback.
4. **Detail window** — drop the right pane (three columns → two). `Cmd+Enter` opens a single independent detail
   window that follows the selection; edit/trash/reveal/code/URL move there and to item shortcuts.
5. **Settings → Keyboard** — per-action recorder (reusing the global-shortcut recorder), conflict warning,
   reset to defaults.
6. **Finish** — Korean/English copy, tester guide shortcut table, keymap harness in CI and preflight, manual
   key-flow check in the real app.

One commit per step; the app stays usable after each step.

## Next scope

- Group add/rename/delete from the keyboard.
- More Vim motions (`Ctrl+D`/`Ctrl+U`, counts).
