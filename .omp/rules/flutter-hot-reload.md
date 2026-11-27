---
description: After changing Flutter lib/**/*.dart files, refresh the running app for this project through Dart MCP.
globs: ["**/lib/**/*.dart"]
---

# Flutter hot reload

- Follow this repository's AGENTS.md and existing test/build commands; these take precedence over generic skills.
- After changing Dart code under lib/ (including app/lib/), connect through Dart MCP only to the running app belonging to this checkout. Register the Flutter package directory as a root (app/ when present, otherwise the repository root).
- Use hot reload for widget rendering and ordinary method changes. Use hot restart when main(), initialization, or global/static state requires reinitialization.
- Skip comment/whitespace-only changes and changes outside lib/. Do not reload after a failed edit, start an app automatically, or connect to another checkout's app. If no matching app or MCP tool is available, report that live reload was not performed.
- Hot reload is not a substitute for the repository's required verification.

# Skill maintenance

The 25 Flutter/Dart skills are vendored in .agents/skills and pinned by skills-lock.json. OMP discovers the same files through the repository-relative .omp/skills link. From the repository root, run npx skills@latest update -p, review the changes, and commit the skill files with the lock file. To add newly published skills, run npx skills@latest add flutter/agent-plugins -a universal --skill '*' --copy -y. Do not use -g for project updates.
