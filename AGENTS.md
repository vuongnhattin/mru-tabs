# Repository Guidelines

- After completing any changes to `native/` (or build/install scripts), always build and test with the developer build by running `./scripts/install.sh --dev` (outside the sandbox if needed, as it installs to `~/Applications/MRUTabs (Developer).app`, updates `NativeMessagingHosts` manifests under `~/Library/Application Support/`, and relaunches the app) so the running `MRUTabs (Developer).app` reflects the latest changes.
- Before modifying event tapping, permissions, routing, overlay rendering, or build scripts, read `docs/LESSONS_LEARNED.md`.
- Always create clean, logical git commits as you work (after completing and verifying each self-contained change or milestone) rather than leaving uncommitted changes at the end of a task.
