# PPA Build System Design

## Background

This repository builds and publishes Debian packages for software not available
in standard distro repositories. Each package has its own build script and
Debian packaging metadata. A GitHub Actions workflow builds each package on a
schedule or when packaging files change, and publishes the resulting `.deb` to
a gh-pages-hosted APT repository.

---

## Design Decisions

### One generic workflow

A single `build.yml` workflow reads per-package config and drives the entire
build, publish, and deploy process. Adding a new package requires only a
`source.yml` and recipe — no workflow changes.

### Recipe directory

Each package has a `recipe/` directory whose entire contents are hashed into
the build key. The convention is: if it affects build output, it lives in
`recipe/`. Config that only affects CI behaviour (caching settings) lives
outside `recipe/` and is excluded from the hash. This avoids maintaining an
explicit list of files to hash — the directory structure enforces what is in
scope.

### Hash-based rebuild detection

Builds are gated on a content hash of all build inputs rather than a version
string. Packaging changes (a fixed postinst, updated build rules, etc.)
naturally trigger a rebuild without a force flag, because the hash changes. A
build record keyed by hash is stored in gh-pages; a target is skipped if and
only if its record already exists. A `--force` flag bypasses this check.

This approach also handles the case where a source package is re-released at
the same version tag — as long as the commit hash differs, the build key
differs.

### Build key and metadata separation

`compute-build-inputs.py` returns two dicts:

- `key`: deterministic inputs that fully identify the build — arch, codename,
  container image, source commit, package name, and per-file hashes of the
  recipe directory. This is hashed to produce the `inputs_key_hash`.
- `meta`: supplementary source information not part of the key — the human-
  readable ref (tag or branch) and the repo URL.

Keeping these separate prevents `meta` fields from affecting whether a rebuild
is triggered, while still making them available in build records for
traceability.

### Canonical JSON hashing

The `inputs_key` dict is serialised using RFC 8785 (JSON Canonicalisation
Scheme) via the `rfc8785` library before hashing. RFC 8785 defines a
deterministic encoding independent of key insertion order, float representation,
and other implementation details that would make ad-hoc JSON serialisation
fragile. The hash is a 32-byte BLAKE2b digest of the canonical form.

### Per-file recipe hashing

The recipe directory is hashed by walking it and computing an individual
BLAKE2b hash for each file. These per-file hashes are stored in the build key
as a `recipe_files` dict, making it possible to inspect which file changed
between two builds by comparing their keys. Symlinks are followed so that
shared scripts hash their target content rather than the link path.

### get-version.sh per package

Version derivation is package-specific. A `get-version.sh` script in each
`recipe/` outputs the upstream version string to stdout. Packages with standard
GitHub release tagging symlink to a shared `scripts/get-version-tag.sh`.
Custom versioning logic lives in the package's own script. The workflow always
calls `recipe/get-version.sh` without needing to know which case applies.

`get-version.sh` may also hardcode parts of the version that are not derivable
from the source or git tags — for example, a pre-release label (`-beta`) that
upstream embeds in source files but does not reflect in tag names, or a
`+git<date>` suffix for projects that do not use release tags at all.

`get-version.sh` lives inside `recipe/` and is therefore hashed — changing
version derivation logic triggers a rebuild.

### caching.yml outside recipe

sccache and cargo registry caching are CI performance optimisations that do not
affect build output. They live in `caching.yml` alongside (not inside)
`recipe/` and are not hashed.

sccache can wrap both Rust and C/C++ compilers, so it is a separate flag from
the Rust toolchain declaration rather than being implied by it. Both
`caching.yml` and `build-deps.yml` are optional; a package with neither needs
no caching or Rust configuration.

### Per-package target overrides over global defaults

`build-targets.yaml` defines the default set of (codename, arch, container)
triples. `source.yml` can override this per package. Most packages inherit the
defaults; exceptions are explicit. This avoids repeating the full target list
in every package config.

### ppa version suffix

Built packages use a UTC timestamp suffix `-ppa<YYYYmmddHHMM>` as the Debian
revision rather than a hardcoded counter. This ensures every rebuild produces a
version APT will offer as an upgrade without manually incrementing a counter.

The timestamp is derived from the git commit time of the last commit that
touched `packages/<pkg>/recipe/`, not from wall-clock time at build time. This
ensures all arch jobs building the same recipe state produce identical ppa
suffixes. Without this, concurrent amd64 and arm64 jobs stamped at different
wall-clock seconds would produce mismatched versions, causing APT's solver to
fail when the `= <exact-version>` dep between arch-specific and arch:all
packages could not be satisfied.

### Pool pruning via GC

When a new build is published, stale build records for the same package +
upstream version + arch are deleted. Pool files are then cleaned up by
`gc-pool.sh`, which collects all filenames referenced by any remaining build
record across all arches for that package, and deletes any pool file not in
that set.

This cross-arch GC is necessary because arch:all packages (e.g.
`forgejo-common`) are produced by every arch job and share a single pool
subdirectory. Direct deletion by one arch job could remove a file still
referenced by another arch's record. By deferring deletion to a GC pass that
considers all arches, files are only removed once no build record anywhere
needs them.

### Single-commit gh-pages history for LFS hygiene

`.deb` files are stored in gh-pages via Git LFS. LFS objects are reference-
counted against commits: an object is only reclaimable once no commit in the
branch history points to it. A normal append-only history would permanently
retain LFS objects for every pruned or superseded `.deb`, even after those
files are removed from the pool, because the earlier commits that added them
would still exist.

To avoid this, every publish amends the single existing gh-pages commit rather
than appending a new one. The branch therefore always has exactly one commit,
so any LFS object removed from the pool is immediately unreferenced and
eligible for pruning. Force-pushing is required as a consequence; this is safe
because gh-pages is a generated branch that is never edited by hand.

### Signing key isolation

A package build runs upstream code: build scripts, test suites and
dependencies fetched at build time. The build container is privileged, so that
code can become root on the runner, and anything else in the same job,
including its secrets, is within its reach. The `build` job therefore has
read-only repository access and never sees `APT_SIGNING_KEY`. Each matrix
entry's `build` job (one package, codename and arch) uploads its build output
and upstream version as a GitHub Actions artifact for a separate `publish` job.

The `publish` job runs only this repository's code, from the commit the
workflow run is for (on a pull request, the PR merged into its base). It is
the only job with the signing key and with write access to gh-pages. It treats
the artifact as untrusted:

- Every `.deb` must be a binary package declared in
  `packages/<pkg>/recipe/files/debian/control` (or that package's `-dbgsym`).
  Every recipe needs a control file listing all the binary packages it builds.
- Every `.dsc` and `.tar.*` must belong to that control file's source package.
- The upstream version is validated again, because it comes from the artifact
  and is written to step outputs, the build record and the commit message.

A compromised build of one package therefore cannot publish packages under
another package's name.

Three limits remain:

- A compromised build can still produce a malicious version of its own
  package, which is then signed normally.
- Every job in a run can upload artifacts under any name, so a compromised
  build could replace another entry's artifact with packages carrying that
  entry's names.
- Build jobs share the Actions cache, so a compromised build could plant cache
  entries that a later build of another package restores.

### Concurrent publish safety

Publish jobs run one at a time (`max-parallel: 1`), so they don't race each
other. Runs on main share a concurrency group that never cancels a run in
progress, so publish jobs from different runs don't overlap either. Other
writers to gh-pages, such as the README workflow, can still push in between.
Each publish clones gh-pages, stages its packages and regenerated APT
metadata, and pushes using `--force-with-lease`. If the push is rejected
(another writer pushed first), the job fetches the new state, resets to it,
re-stages its own packages on top (so the combined result contains both
writers' changes and fully regenerated metadata), and retries. Up to three
attempts are made.

### Python for complex logic

Shell is used for simple per-package scripts (`get-version.sh`, `build.sh`).
Python is used where YAML/JSON manipulation, file walking, or hash computation
would produce unreadable shell: build key computation, matrix generation, and
source resolution.

---

## Build Flow

The workflow defines six jobs. `build`, `publish` and `manage-issues` run once
per matrix entry.

**`generate-matrix`** (runs once): `generate_matrix.py` calls `resolve_source.py`
for each package to resolve `source.yml` to a pinned commit, then
`compute-build-inputs.py` for each (package, codename, arch) triple to produce
a `{key, meta}` pair. Each key is hashed; if a matching build record already
exists on gh-pages the target is skipped. The surviving targets form the CI
matrix. The current gh-pages SHA is also captured here so the `deploy-pages`
job can detect whether any publish job actually pushed.

**`build`** (one job per matrix entry, with read-only repository access):

1. `parse-build-config.py <package>` reads `caching.yml` and `build-deps.yml`
   and emits GitHub Actions step outputs that control the subsequent install
   steps (apt deps, Rust toolchain, sccache, etc.).
2. The source repo is cloned and the pinned commit checked out.
3. `recipe/get-version.sh <src>` is called to obtain the upstream version
   string, which `check-upstream-version.sh` validates.
4. `recipe/build.sh <version> <src> <pool> <codename>` runs the package-specific
   build. Each current package's `build.sh` copies `recipe/files/debian/` into
   the source tree and delegates to `scripts/build-deb.sh`, which:
   - Sources `maintainer.sh` for maintainer identity (`DEBEMAIL`, `DEBFULLNAME`).
   - If `debian/source/format` is present, creates an `.orig.tar.gz` from the
     git checkout and does a source+binary build; otherwise binary-only.
   - Runs `mk-build-deps` to satisfy `Build-Depends`.
   - Runs `dch` to prepend a timestamped changelog entry.
   - Runs `dpkg-buildpackage` and moves all produced files (`.deb`, `.dsc`,
     `.tar.*`) to the pool directory.
5. The build output and upstream version are uploaded as an artifact for the
   `publish` job.
6. On main, the job's final status (`success` or `failure`) is uploaded as a
   small artifact for consumption by `manage-issues`.

**`publish`** (one job per matrix entry, run one at a time once all builds
have finished; see "Signing key isolation"):

1. Downloads the entry's build artifact. If the build failed or was cancelled
   there is none, and the job fails.
2. Validates the version again, and runs `check-publish-artifacts.sh` to check
   that every package belongs to this recipe.
3. The `publish-ppa` action clones gh-pages and stages the publish: it deletes
   stale build records for the same upstream version and arch, copies the built
   files into the pool, writes a new build record, then runs `gc-pool.sh`
   to remove any pool files no longer referenced by any record across all
   arches. `update-repo.sh` regenerates and signs the APT `Packages`,
   `Sources`, and `Release` indices. The staged result is then committed and
   pushed, retrying as described in "Concurrent publish safety". Outside main
   this is a dry run: it stages but doesn't push.
4. On main, the job's final status is uploaded as an artifact for
   `manage-issues`.

**`manage-issues`** (one job per matrix entry, main branch only): Downloads the
status artifacts from the corresponding `build` and `publish` jobs and calls
`manage-build-issue.sh` with the build's status, or the publish status if the
build succeeded. On failure, opens a GitHub issue if one is not already
open for that package/codename/arch combination. On success, closes any open
issue. Runs in a separate job on the GitHub-hosted runner (not inside the build
container) so that the `GITHUB_TOKEN` with `issues: write` is never accessible
to the package build.

**`all-builds-passed`** (runs once): Checks that `generate-matrix` succeeded
and that no `build` or `publish` job failed (cancelled or skipped jobs don't
count as failures); used as a required status check on the main branch.

**`deploy-pages`** (runs once on main, after all publish jobs, including when
some builds or publishes failed): If gh-pages changed since the SHA captured
in `generate-matrix`, the `deploy-site` action deploys the updated gh-pages
branch to GitHub Pages.

---

## File Layout

```
build-targets.yaml              # default (codename, arch, container) targets

packages/<pkg>/
  source.yml                    # repo URL, version strategy, target overrides
  caching.yml                   # sccache/cargo flags (not hashed)
  recipe/                       # everything here is hashed into the build key
    build.sh                    # compile + package
    build-deps.yml              # apt packages, optional rust section
    get-version.sh              # outputs version string (may be a symlink)
    files/                      # auxiliary files consumed by build.sh
      debian/                   # debian packaging metadata

scripts/
  build-deb.sh                  # shared script: stamp changelog, run dpkg-buildpackage, collect artifacts
  check-deb-arch.sh             # verifies ELF binaries in a .deb match its declared architecture
  check-publish-artifacts.sh    # checks a build's output only contains the recipe's own packages
  check-upstream-version.sh     # validates an upstream version string
  go-cross-env.sh               # sets GOARCH/CC/CGO_ENABLED for cross-compilation (source this)
  maintainer.sh                 # exports DEBEMAIL/DEBFULLNAME for dch
  manage-build-issue.sh         # opens/closes GitHub issues tracking build failures
  compute-build-inputs.py       # outputs {key, meta} for a build target
  generate_matrix.py            # computes hashes and builds the CI matrix
  get-version-tag.sh            # shared get-version for latest-release packages
  parse-build-config.py         # emits GitHub Actions outputs from caching.yml / build-deps.yml
  resolve_source.py             # resolves source.yml to a commit + ref
  rust-cross-env.sh             # sets RUST_TARGET/CARGO_TARGET_*_LINKER for cross-compilation (source this)
  gc-pool.sh                    # removes pool files unreferenced by any build record
  update-repo.sh                # regenerates APT Packages, Sources, and Release indices

.github/
  workflows/
    build.yml                   # single generic workflow
  actions/
    publish-ppa/                # stages debs, regenerates APT metadata, pushes
    deploy-site/                # deploys gh-pages to GitHub Pages
```

---

## Config File Schemas

### source.yml
```yaml
repo: https://github.com/lldap/lldap
track: latest_release           # or: pin: <commit-hash>

targets:                        # optional override of build-targets.yaml
  - codename: trixie
    arch: amd64
    container: debian:trixie
```

### build-deps.yml
All keys are optional; the file itself may be omitted entirely.
```yaml
apt:                            # optional list of apt packages
  - build-essential
  - pkg-config

rust:                           # optional; enables rustup install
  toolchain: stable
  targets:
    - wasm32-unknown-unknown
  cargo_tools:
    - wasm-pack
```

### caching.yml
```yaml
# sccache can be enabled with persistence (default) or without:
sccache: true                   # wrap compilers with sccache; persist cache between runs
sccache:                        # dict form: enable sccache but skip cache save/restore
  persist: false
cargo: true                     # cache cargo registry index and crates
```

---

## Build Key and gh-pages Records

`compute-build-inputs.py <package> <arch> <codename> <container>` outputs:

```json
{
  "key": {
    "arch": "<arch>",
    "codename": "<codename>",
    "commit": "<full git commit hash>",
    "container": "<container image>",
    "package": "<package>",
    "recipe_files": {
      "build-deps.yml": "<blake2b>",
      "build.sh": "<blake2b>",
      "files/debian/changelog": "<blake2b>"
    }
  },
  "meta": {
    "ref": "<tag or branch>",
    "repo": "<upstream repo URL>"
  }
}
```

`generate_matrix.py` hashes `key` via RFC 8785 + BLAKE2b to produce
`inputs_key_hash`. A build record is stored at
`builds/<codename>/<package>/<arch>/<inputs_key_hash>.json`:

```json
{
  "inputs": {
    "key": { "...": "..." },
    "meta": { "ref": "<tag or branch>", "repo": "<upstream repo URL>" }
  },
  "output": {
    "files": ["<package>_<package_version>_<arch>.deb"],
    "meta": {
      "built_at": "<ISO 8601 timestamp>",
      "package_version": "<upstream_version>-ppa<YYYYmmddHHMM>",
      "run_url": "<Actions run URL>",
      "upstream_version": "<upstream_version>"
    }
  }
}
```
