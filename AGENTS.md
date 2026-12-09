# AGENTS.md

Instructions for any AI agent working on this repository, locally or through GitHub.

Before planning, reviewing or changing anything, read, in this order:

1. [AI_AUTHORIZATION.md](AI_AUTHORIZATION.md): what an AI assistant is and is not authorized to do.
2. [DEVELOPMENT_METHODOLOGY.adoc](DEVELOPMENT_METHODOLOGY.adoc): how work is done and handed over.
3. [CLAUDE.md](CLAUDE.md): project rules and security boundaries. They apply to every assistant,
   not only to Claude Code.
4. [GOVERNANCE.md](GOVERNANCE.md) and [CONTRIBUTING.md](CONTRIBUTING.md): authority and process.
5. [docs/BRANCH_MANAGEMENT.md](docs/BRANCH_MANAGEMENT.md): branch lifecycle and source promotion.
6. [docs/index.adoc](docs/index.adoc): the documentation entry point.

If you cannot read one of these files, say so instead of assuming its content.

To establish whether `development`, `staging` and `production` are consistent, run
`tool/check_branch_progression.sh --fetch` (read-only) and report its result. Do not
infer it from ahead/behind commit counts: promotion merge commits make those misleading.
