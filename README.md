# Rituel

A [Zeron](https://zeron.sh) plugin for prompts you run again and again: a weekly customer follow-up, a daily SEO check. Each is a Markdown file in a folder you choose; Rituel lists them in a sidebar page, where you run one by hand, and starts the scheduled ones on time in a new chat of their project.

## Prompts

One `.md` file per prompt (`README.md` and files starting with `_` are skipped):

```markdown
---
name: Customer follow-up
project: my-app
schedule: weekly mon 09:00
---
Go through last week's signups and support mail, and tell me what needs an answer.
```

- `project`: the name of a Zeron project. The chat starts there.
- `schedule` (optional): `daily 09:00`, `weekdays 09:00`, `weekly mon 09:00` or `weekly mon,thu 18:30`, in your local time. Without it, the prompt runs only by hand.
- `name` (optional): defaults to the file name.
- `harness`, `model`, `effort` (optional): what the chat runs on, else Zeron's defaults.

Keep the folder in a repository and your prompts are versioned like the rest.

## Schedules

The schedule runs in Rituel's service, so it needs Zeron running, not its window. A run that was due while Zeron wasn't running is not caught up: the page marks it missed and you get a notification, with Run there if you still want it. A prompt added after its time, or whose schedule changed, waits for the next one.

Pause stops a prompt's schedule on this device without touching its file (Run still works); Resume picks up at its next time, without catching up on what fell due meanwhile.

The chevron at the end of a row shows the prompt, rendered as Markdown, with the harness, model and effort it sets.

## Install

In Zeron, Settings → Plugins → Install…, from `joris-gallot/rituel`. Then choose your prompts folder in Settings → Plugins → Rituel.

It asks to start chats as you (`messages.send`), to run `ls` and `cat` to read the prompts folder (`commands`, `files.read` to watch it), to know your projects (`sessions.read`), to open the chats it started (`navigate`) and to notify you (`notifications`).

## Develop

Zeron loads the plugin from `~/.zeron/plugins/rituel`, re-signs it and reloads it on every save. Keep the repository there and never move it: Zeron doesn't follow a symlink in its plugins folder, and a plugin whose folder goes away is removed with everything it stored. Link from your workspace to it instead.

`prompt.luau` parses a prompt file and its schedule, `service.luau` reads the folder and keeps the schedule, `init.luau` draws the page. `zeron.luau` is Zeron's SDK. The guide: `~/.zeron/docs/plugins.md`.

## License

MIT
