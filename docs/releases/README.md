# Writing release copy

Starting with 1.9.0, every stable patch, minor and major version needs one
reviewed Markdown file. Copy [TEMPLATE.md](TEMPLATE.md) to `X.Y.Z.md` and
replace every example. See [1.9.0](1.9.0.md) for a complete example.
Keep published files and historical releases unchanged.

## Editorial checklist for maintainers and AI assistants

- Write in natural, concise English for people using a native Mac terminal.
  Explain outcomes and relevant limitations. Avoid emoji, exclamation marks,
  hype such as “Revolutionary”, “Ultimate” or “Game-changing”, and internal jargon.
- The first line is `# X.Y.Z — English Title`. Match the filename exactly.
  Use one space on either side of the em dash. Use Title Case, usually
  one to four words. Ampersands, quotation marks and dashes are fine.
  Omit the product prefix, tag prefix and repeated version numbers.
- Put a unique, bold tagline of about 3–10 words on its own line. The
  permanent brand line is “A fast, focused terminal. Made for Mac. Built in Swift.”
  Reserve it for the brand. Choose a fresh title and tagline for each release.
- Write one overview paragraph, usually two or three sentences. Give the
  reader a reason to update without repeating the list below. Maintenance
  releases may be shorter.
- After `### Highlights`, use one line per item in the form
  `- **Feature Name** — Short user-facing description.` Aim for one to three
  on patches and three to six on larger releases. Put the most useful first.
  A short closing line after the list is optional.
- Save as UTF-8. Separate blocks with one blank line. Keep each paragraph
  on a single line. Use plain text inside fields. Keep links, code, credits,
  configuration details and the full list of changes in
  [Unreleased](../../CHANGELOG.md#unreleased).
- Check every statement against the exact candidate. Require reproducible
  measurements for numbers. Never invent features, security promises, test
  results or performance claims. Exclude private data, temporary paths,
  agent numbers and session identifiers. Stop if approved wording conflicts
  with delivered behavior and obtain corrected copy before dispatch.

## Review before dispatch

From the repository root run the following, substituting the intended bump.

```sh
python3 -B scripts/prepare-release.py --check-copy
python3 -B scripts/prepare-release.py --bump minor --preview
```

Review the title, introduction, technical notes, credits, installation and
checksum instructions. Use `--preview notes`, `--preview changelog`,
`--preview sparkle`, `--preview social` or `--preview json` for separate
outputs. The JSON includes the build and tag. Offline previews leave files
and Git refs unchanged. The website takes its version from the first
numeric CHANGELOG heading. Social text is for manual use only.

The Sparkle preview takes the tagline and first five highlights, or every
item on a shorter list. It is deliberately offline. Older clients cannot
authenticate extra feed prose with the archive signature. Keep the existing
feed allowlist and signer boundary until the supported clients and security
review permit a new format. Never edit a signed feed to insert copy.

See [Releasing](../RELEASING.md) for preflight, dispatch and recovery.
