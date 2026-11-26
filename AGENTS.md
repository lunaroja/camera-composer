<!-- second-brain-repository-bootstrap:v1 -->

# Repository Agent Guide

This file owns the project's instructions for maintainers, contributors and coding
agents. It must be usable without a maintainer's private repositories, personal
accounts or machine paths. Personal agent configuration may supplement this guide
in its owner's environment; it does not replace project policy or grant access.

## Task-Start Synchronization

Before repository inspection, planning or edits:

1. Run `.codex/bin/repository-preflight` from inside this repository. It uses
   Git only, fetching and fast-forwarding a clean checkout's tracking branch.
2. Preserve dirty, detached, untracked or diverged work. Never reset, clean,
   force, auto-stash or overwrite work to make the preflight pass. Use a clean
   checkout based on the freshly fetched primary branch when appropriate.
3. Read this current guide and the project's contribution/release instructions.
   If working on a feature/release branch, update primary in its clean worktree
   first and follow the project's policy for incorporating it. The preflight
   checks the current branch; it does not prove that primary is incorporated.

## Project Instructions

Maintain the project's purpose, setup, architecture, validation commands,
contribution/review/branch policy, release/deployment authorization, privacy and
source-of-truth rules here or in linked project-owned guides. Document supported
contributor setup and privileged maintainer roles separately. Keep personal reply
preferences, private context and maintainer-specific credential tooling outside
this shared contract. Do not assume direct-to-primary delivery for a shared
project; follow its actual workflow.

## Camera Composer

Camera Composer is a macOS desktop utility for USB webcam control, with particular
support for Opal C1 manual focus and testing camera reconnects. The fork owns
its Swift source, public issues and build steps. The MIT-licensed upstream
provenance is in the README and license.

Use the README's Xcode test command for Swift changes. For discovery, camera
controls or preview changes, also verify a real webcam on macOS. Keep USB
enumeration, AVFoundation availability, verified control readback and live
preview evidence distinct. Changes to the local preview must not affect the
physical feed used by meeting applications. Handoff acceptance requires an
actual two-host display switch; synthetic or local-only tests cover a subset.

Maintainers can land scoped changes on the fork's main branch after validation.
External contributions use pull requests. Internal builds are signed with the
maintainer's existing local development identity using the documented script.
Source contributions do not authorize a binary release or upstream submission.
Do not commit camera frames, private screenshots, raw host logs, hardware
serial numbers, certificates, profiles, or private keys.
