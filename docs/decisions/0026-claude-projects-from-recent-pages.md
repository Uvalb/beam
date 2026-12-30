# 0026: Claude Code projects come from Claude's recently visited pages

Date: 2026-12-30

## Context
Claude Code projects live on Claude's servers, not in the sessions store Beam reads (0014), so typing a project's name found nothing. `claude://code/project/<id>` opens one. The only place on disk that pairs a project's id with its name is Claude desktop's list of recently visited pages, a JSON value in its Chromium session storage (LevelDB), under a key containing `-cmdk-navigation-history:`. It holds at most 30 pages from the last 30 days.

## Decision
Read that list, following 0014's rules: read only, names only, fail closed, own file. Pages that aren't projects (sessions, threads, chats) are ignored.

- **Own LevelDB reader** (`LevelDB.swift`, logs and tables, using the existing Snappy decoder) instead of a dependency: Beam only needs to list records, not query or write.
- **Beam keeps the names** in `~/Library/Application Support/Beam/claude-projects.json`, because Claude's list is short-lived. A name is dropped 90 days after the project was last opened: Beam can't tell a deleted project from a forgotten one, so dead rows must expire.
- **Own result kind**, by default ranked just before Claude sessions (last, for someone who already reordered kinds, like any new kind: 0016), with its own switch in Settings.

Considered: Claude's API. Rejected as in 0014 (network access and a stored token).

## Consequences
- A project never opened in Claude desktop on this Mac isn't found.
- A deleted project can stay listed for up to 90 days.
- Projects from every account and organization used in Claude desktop on this Mac are listed together, as sessions are. After switching, the other one's projects stay until they expire; whether their links open then wasn't checked.
- If Claude renames the storage key, projects just stop updating with no "stopped working" row: a missing list also happens when Claude clears its session storage, so it can't count as broken (0015). A list that is there but unreadable does, and so does finding no list while some storage file is unreadable.
