# CLAUDE.md guidance (researched 2026-12-19)
Sources: M = https://code.claude.com/docs/en/memory | B = https://code.claude.com/docs/en/best-practices | Z = https://github.com/zed-industries/zed/blob/main/AGENTS.md

## What belongs
- Only what Claude can't work out from the code (B "Keep CLAUDE.md short"): exact build/test/lint/typecheck commands + how to run ONE test; misleading code areas; team decisions not in repo; anything corrected twice.
- Verification: "the single most useful line in your CLAUDE.md is the command that runs [the check]" (B). Give only the command (e.g. `cargo clippy --workspace -- -D warnings`, `cargo test -p <crate>`), so Claude can self-check.
- Gotchas/env needs (e.g. required system deps, feature flags, platform quirks).
## What doesn't
- Architecture/file-layout descriptions ("Claude reads the repo itself") (B, "old advice" table).
- Task-specific procedures (release, migration) -> skills (load on demand) (M).
- Rules that must never be broken -> hooks / permissions.deny, not prose. CLAUDE.md is context, not enforcement (M, B).
- Personal prefs -> gitignored CLAUDE.local.md (M, B).
## Length/structure
- Target <200 lines per file; longer reduces adherence (M "Write effective instructions").
- Group under markdown headers + bullets, not dense paragraphs (M). Sample in B uses just `# Commands / # Conventions / # Gotchas`.
- No contradictions across CLAUDE.md, nested files, .claude/rules; audit periodically; `/doctor prompt-audit` finds stale/conflicting/missing-file refs (M).
- `/init` generates a draft; "from there the work is mostly removing lines" (B). `/doctor` suggests cuts.
- Block-level HTML comments `<!-- -->` are stripped before injection: free maintainer notes (M).
## Specific + checkable (M, verbatim examples)
- "Use 2-space indentation" not "Format code properly"; "Run `npm test` before committing" not "Test your changes"; "API handlers live in `src/api/handlers/`" not "Keep files organized".
- Zed bar for a new rule (Z): non-obvious, repeatedly encountered, specific. "Rules should be traps to avoid, not maps to follow."
## Emphasis
- B: IMPORTANT/ALL CAPS is old advice; current models follow plain lines, and emphasis "mostly makes Claude over-apply the rule". If a line is still missed: file too long (shorten) or it's an absolute rule (hook/deny). Write plainly.
## Imports
- `@path/to/file` expands inline at launch; relative to the containing file; max depth 4 hops (M). Organises but does NOT cut context cost. External imports prompt for approval.
- AGENTS.md: Claude reads it only if no CLAUDE.md exists up the tree; otherwise put `@AGENTS.md` in CLAUDE.md to share one file with other tools (M "AGENTS.md").
## Nested / per-directory
- CLAUDE.md in ancestors of cwd loads at launch; subdirectory CLAUDE.md loads on demand when Claude reads/edits a file there (M). Put crate-specific rules in `crates/foo/CLAUDE.md`.
- `claudeMdExcludes` to skip irrelevant ones in monorepos (M).
## .claude/rules
- One topic per file (`testing.md`), discovered recursively. No `paths:` frontmatter = loaded at launch like CLAUDE.md; with `paths: [glob...]` = loaded only when matching files are opened (M). Good fit: `paths: ["**/*.rs"]` Rust style, `paths: ["**/Cargo.toml"]`.
- User-level `~/.claude/rules/` loads before project rules; conflicts resolved arbitrarily, keep consistent (M).
## Keeping in sync
- Review on a schedule; delete stale lines; `/context all` confirms what loaded (B). Zed: agents propose AGENTS.md changes in the PR description rather than editing inline; "no drive-by additions" (Z).
- Anthropic engineering blog post "Claude Code: Best practices for agentic coding" (anthropic.com/engineering/claude-code-best-practices): NOT fetched; docs above supersede it. Unverified.

## Real Rust repo: zed-industries/zed AGENTS.md (186 lines) (Z)
Headings: Rust coding guidelines / Timers in tests / GPUI (Context, Window, Entities, Concurrency, Elements, Input events, Actions, Notify, Entity events, Build guidelines) / Pull request hygiene / Crash Investigation / Rules Hygiene (high bar for new rules; what NOT to put in AGENTS.md).
Style, verbatim:
- "Avoid using functions that panic like `unwrap()`, instead use mechanisms like `?` to propagate errors."
- "Never silently discard errors with `let _ =` on fallible operations."
- "Never create files with `mod.rs` paths - prefer `src/some_module.rs` instead of `src/some_module/mod.rs`."
Pattern to copy: short imperative rules with a concrete alternative; framework-specific section; PR-title/body format; a self-policing "Rules Hygiene" section.

## Could not verify
- Zed's CLAUDE.md/.rules: raw URLs 404'd; couldn't tell whether CLAUDE.md is a symlink to AGENTS.md (the AGENTS.md page itself was only summarised by the fetch tool, not read in full).
- No other Rust repo (e.g. ripgrep, tokio, uv) was checked.
- Anthropic engineering blog post not fetched. Doc version-specific details (AGENTS.md reading needs Claude Code >= v2.1.277) as stated on M.
