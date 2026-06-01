# @gocode/notify

Free phone notifications for any coding agent — **Cursor, Claude Code, OpenCode,
or any Ralph/Homer loop** — delivered to your phone via the [GoCode](https://oh.jeltechsolutions.com)
app + FCM.

> **Status: scaffold.** This package is being built milestone-by-milestone. The
> CLI entrypoint and test runner are wired; individual subcommands
> (`login`, `send`, `test`, `setup`, `status`, `mcp`, `uninstall`) land in
> subsequent milestones. Full install/pairing/troubleshooting docs are tracked
> as a later task (PRD Milestone G).

## Develop

```bash
cd tools/gocode-notify
npm install
npm run build      # compile TypeScript -> dist/
npm test           # builds, then runs node --test on dist/test/
npm run typecheck  # type-check only, no emit
```

Zero runtime dependencies (Node built-in `fetch`/`fs`/`readline`); the only
dev dependencies are `typescript` and `@types/node`. Tests use Node's built-in
test runner (`node:test`).

## Layout

| Path | Purpose |
|---|---|
| `src/cli.ts` | `gocode-notify` bin entrypoint + command dispatcher |
| `src/version.ts` | Single source of truth for the version |
| `test/` | `node:test` smoke + unit tests |
