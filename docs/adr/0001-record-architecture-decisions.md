# 0001. Record architecture decisions

**Status:** Accepted, 2026-12-09

## Context

Design choices in uplift-connect, such as how the app shares the desk's Bluetooth link or which process writes the usage log, live only in code, commit messages, and agent transcripts. Human and AI contributors reopen settled questions because nothing says why the code is the way it is.

## Decision

We record each architecture decision in a numbered Markdown file in `docs/adr/`, named `NNNN-kebab-title.md`, and list it in [`README.md`](README.md). A record has a title that states the decision, a **Status** line (Proposed, Accepted, or Superseded by NNNN) with its date, and the sections **Context**, **Decision**, **Alternatives**, and **Consequences**.

A record goes in the same commit as the change it describes. Once accepted, its decision is not edited: a new record supersedes it, and the old record's status changes to "Superseded by NNNN".

## Alternatives

- **Decisions in commit messages and pull requests only.** They are hard to find once the code moves, and nothing marks a decision as replaced.
- **One design document, edited in place.** It shows the current design but loses the reasons for past choices and the options rejected.

## Consequences

- A change that picks between designs carries a short record, which adds a little work to that pull request.
- Contributors can check whether a question has been settled before reopening it.
