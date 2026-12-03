# Packaging notes: Roundcube 1.7

## Motivation

Roundcube 1.7 adds OAuth/OpenID Connect features that 1.6 lacks: OIDC
discovery, PKCE, OAUTHBEARER, and session invalidation via RP-initiated
and back-channel logout. Debian only packages 1.6 (`debian/latest` on salsa
is 1.6.19), so this package builds 1.7 from Debian's 1.6 packaging.

## Sources

- Upstream: <https://github.com/roundcube/roundcubemail>, pinned via
  `source.yml` at tag `1.7.7`, commit
  `a661375f284e15c8b5d83eabde95ba154502d42a`. It's pinned rather than
  using `track: latest_release` for two reasons. Roundcube maintains two
  concurrent release lines, and `latest_release` can't express "stay on
  1.7.x". More importantly, each bump needs the release checklist below
  worked through by a human: several patches are justified only for the
  pinned commit, so building against whatever is newest would skip that
  review.
- Debian packaging base: <https://salsa.debian.org/roundcube-team/roundcube>,
  `debian/latest` branch (1.6.19+dfsg-1). `debian/` started as a copy of
  that branch, with its patches adapted to 1.7.

## Patch series (`debian/patches/`)

Most of salsa's patches are upstream fixes that 1.7 already contains, so
they aren't carried.

### Carried over unchanged from Debian

`dbconfig-common-support.patch`, `debianize-config.patch`,
`use-enchant.patch`, `default-charset-utf8.patch`,
`debianize-password-plugin.patch`, `map-sqlite3-to-sqlite.patch` (Debian bug
#714727), `use-embedded-jquery-for-http-authentication.patch`,
`rename-python-to-python3.patch`, `use-system-JQueryUI.patch`.

### Debian patches adapted for 1.7

- `fix-install-path.patch` - Debian's patch (by Guilhem Moulin) hardcodes
  `INSTALL_PATH` to `/var/lib/roundcube/` in `bin/*.sh`,
  `installer/index.php` and `program/include/iniset.php`.
  `tests/bootstrap.php` reads it from the `RCUBE_INSTALL_PATH` environment
  variable instead. This version gives `installer/index.php` the same
  `RCUBE_INSTALL_PATH` fallback, because `tests/Public/InstallerTest.php`
  serves `installer.php` straight from the source tree, where
  `program/include/iniset.php` isn't at the hardcoded path.
- `update-script.patch` - on every upgrade the postinst runs
  `bin/update.sh` with `DEBIAN_PKG=1` to merge the old config into
  `config.inc.php.dpkg-new`. Schema upgrades are dbconfig-common's job
  (see "Database migrations" below), so in this mode the patch skips
  `update.sh`'s schema step. Since 1.7.6, `update.sh` exits 1 when its
  `$success` flag is false. Its config checks set the flag to false even
  when they find nothing (`check_config()` returns an array of empty
  lists, which PHP treats as true), and only the schema step sets it back
  to true. So the patch makes the skipped schema step set
  `$success = true` itself. Without that, every upgrade fails in the
  postinst, which runs under `set -e`.
- `Avoid-dependency-on-new-package-mlocati-ip-lib.patch` (Debian bug
  #1131182) - upstream's fix for **CVE-2026-35540** depends on
  `mlocati/ip-lib` (IPLib), which Debian doesn't package. The CVE is an
  SSRF via obfuscated IP literals in `is_local_url()`, which decides
  whether a URL points at the local network (e.g. before the CSS proxy
  fetches it). This patch reimplements what upstream uses the library for:
  - Parsing: `inet_pton2()`, from Debian's original version of this
    patch, accepts obfuscated IPv4 literals such as `0x7f.1` that
    browsers resolve but `inet_pton()` rejects.
  - Range checks: `is_ip_in_range()` matches CIDR entries against
    `inet_pton()` output. It also serves the `proxy_whitelist` checks.
    Like IPLib, it ignores entries with a malformed prefix.
  - IPv4 embedded in IPv6: for 6to4 (`2002::/16`) and IPv4-mapped
    (`::ffff:a.b.c.d`) addresses, upstream extracts the IPv4 address and
    range-checks that. `extract_embedded_ipv4()` does the same. It also
    handles the deprecated IPv4-compatible form (`::a.b.c.d`, RFC4291
    2.5.5.1), which `inet_pton(3)` still parses, so PHP and curl do too.
    Upstream misses that form, so `https://[::127.0.0.1]` isn't local
    there. Only the extracted address is checked, never the whole
    prefix, because these forms can carry a public address:
    `[::8.8.8.8]` must not count as local. NAT64 addresses
    (`64:ff9b::/96`, `64:ff9b:1::/48`) embed an IPv4 address too, but are
    the exception: upstream treats every address in those prefixes as
    local without extracting anything, since a NAT64 gateway translates
    them to IPv4 addresses that may be private. This patch keeps that.
  - nip.io-style hosts: services such as nip.io resolve names like
    `127.0.0.1.nip.io` to the IP written in the name. Upstream's
    `xip_ip()` recognises a fixed list of such domains and checks the
    embedded IP instead. Its branch for the 32-hex-digit IPv6 form
    (`00000000000000000000000000000001.nip.io`) always fails, because
    `IPv6::fromWords()` is passed 16 byte strings rather than 8 integer
    words, so those hosts slip past the check. This patch's version
    works. The domain list only stops lazy attempts:
    `is_local_url()` never resolves hostnames, so any attacker-controlled
    name pointing at a local address gets through.

  The IPv4-compatible and nip.io gaps are both still open upstream as of
  1.7.7. Both are minor but worth reporting: modern Linux doesn't route
  `::a.b.c.d` to the embedded address, and the nip.io list is easy to
  bypass anyway. The patch also carries Debian's CVE-regression test
  cases, with extra cases for the behaviour above.
- `update-composer-pear-package-names.patch` - renames `pear/*` requires to
  `pear-pear.php.net/*` (pkg-php-tools' naming convention for PEAR-channel
  packages) and relaxes `~`/`^` version operators to `>=`.
- `fix-autoload-locations.patch` (Debian bug #1040705) - adds a
  `stream_resolve_include_path()`/`include_once` guard to
  `program/actions/contacts/qrcode.php` and
  `program/include/rcmail_oauth.php`. This build never runs
  `composer install`, so there's no `vendor/autoload.php`, and the only
  autoloader is `rcube_autoload()` in `program/lib/Roundcube/bootstrap.php`.
  That assumes a class's namespace maps directly onto its directory, which
  holds for `php-guzzlehttp-guzzle` but not for `php-bacon-qr-code`: it
  installs under an extra `Bacon/` prefix
  (`/usr/share/php/Bacon/BaconQrCode/...`). Without the guard, QR-code
  contact export is silently unavailable even with `php-bacon-qr-code`
  installed. The patch header explains where the guard goes in
  `qrcode.php`, whose `use BaconQrCode\...` imports sit above its header
  comment.

### Patches new in this package

- `trim-jsdeps-to-unpackaged-libs.patch` - trims `jsdeps.json` to the
  libraries this package doesn't source another way (see "JS/CSS
  dependency strategy" below), so it matches what the build actually does.
- `lower-guzzle-crypt_gpg-floors-for-trixie.patch` - upstream requires
  `guzzlehttp/guzzle ^7.10.0` and `pear/crypt_gpg ~1.7.0`. Trixie ships
  `php-guzzlehttp-guzzle` 7.9.2-0.1 and `php-crypt-gpg` 1.6.11-1, both
  below those floors. This is safe **for the pinned commit only**. Guzzle
  7.10.0's only change is PHP 8.5 support. Crypt_gpg 1.7.0 only replaces an
  internal PEAR dependency (`console_commandline`), and the enigma plugin
  doesn't use `PinCliParameters`, `SimpleCliWrapper` or
  `Console_CommandLine` directly. It needs re-justifying at every bump (see
  the release checklist): if upstream starts using newer APIs, the package
  still builds, against a library that's too old.
- `drop-symfony-polyfill-php84-dep.patch` - upstream also requires
  `symfony/polyfill-php84`, which Debian doesn't package. Upstream needs it
  for PHP 8.4 APIs, chiefly the `Pdo\Mysql` class used by
  `program/lib/Roundcube/db/mysql.php`. Trixie's PHP 8.4 and resolute's
  PHP 8.5 provide that natively whenever `pdo_mysql` is loaded, which
  `roundcube-mysql`'s `php-mysql` dependency ensures. So dropping the
  `composer.json` requirement is enough.
- `backport-php85-array-first-last.patch` - upstream requires
  `symfony/polyfill-php85`, which isn't packaged anywhere in Debian.
  `array_first()` and `array_last()`, added to PHP in 8.5, are called at
  30+ sites, so trixie's PHP 8.4 needs them. The patch defines the two
  functions in `program/include/iniset.php`, the bootstrap shared by the
  web and CLI entry points. They're copied from the polyfill's `Php85.php`
  and guarded by `function_exists()` and `PHP_VERSION_ID < 80500`, so they
  do nothing on PHP 8.5 or later.
- `provide-tests-autoloader.patch`, `mark-qrcode-test-flaky.patch`,
  `drop-slow-test-detector-extension.patch` - make the upstream test suite
  run at build time. See "Tests" below.

## `debian/control`

- `php-guzzlehttp-promises` and `php-league-commonmark` are added to
  `Build-Depends`: 1.7 requires them and salsa's 1.6 control doesn't list
  them.
- `libjs-less` is added to `roundcube-core`'s `Depends`. Debian's own
  `roundcube-core.links` symlinks `usr/share/javascript/less/less.min.js`,
  but nothing in Debian's `Depends` provides it. `node-less` in
  `Build-Depends` is a different thing: the Node.js LESS compiler that
  builds the elastic skin's CSS, not the LESS.js library the browser loads.
- `debhelper-compat` is 13 rather than salsa's 14. Trixie's debhelper
  (13.24.2) doesn't support compat 14; only trixie-backports does.
  `debian/rules` relies on nothing specific to compat 14 (it calls
  `dh_installsystemd` explicitly). This is edited directly, not via a
  patch, because `recipe/build.sh` runs `mk-build-deps` on `debian/control`
  before quilt patches are applied. Any other `Build-Depends` change has
  to be made directly in this file for the same reason.
- `Maintainer` follows this PPA's convention. `Uploaders`, `Vcs-Git` and
  `Vcs-Browser` are dropped, as for the PPA's other packages.

## `debian/rules`

Changes from salsa's version:

- The config-test symlink points into `.ci/` (upstream moved it from
  `.github/`).
- `composer.json` is installed, since upstream no longer ships
  `composer.json-dist`.
- The `jqueryui` plugin's bundled `js/i18n/` datepicker files are removed
  before that path is symlinked to the `libjs-jquery-ui` package's copy.
- `dh_auto_test` runs the upstream test suite (see "Tests" below). The
  `qrcode` test group is excluded on 32-bit architectures only, matching
  Debian's control file, which drops `php-bacon-qr-code` there because
  BaconQrCode doesn't work on 32-bit
  (<https://github.com/Bacon/BaconQrCode/issues/76>).

## JS/CSS dependency strategy

Debian's packaging uses three approaches for Roundcube's bundled
third-party JS. This package follows the same split, with one extra
library (`openpgp`, used by the enigma plugin since 1.7):

1. **Symlink to a Debian package** (`debian/roundcube-core.links`, plus
   `execute_after_dh_link` in `debian/rules`) for everything Debian
   packages: `libjs-jquery`, `libjs-jquery-ui`, `libjs-jquery-minicolors`,
   `libjs-bootstrap4`, `libjs-jstimezonedetect`, `libjs-codemirror`,
   `libjs-less`.
2. **Fetch at build time** for libraries Debian doesn't package:
   `tinymce`, `tinymce-langs` and `openpgp` (OpenPGP.js). Debian would
   import these as extra upstream tarballs. This PPA's build containers
   have network access, so `recipe/build.sh` downloads them and checks
   each against a recorded sha256, including `tinymce-langs`, which
   upstream's `jsdeps.json` doesn't hash. It unpacks them to the top-level
   directories `debian/rules` expects: `tinymce_5.10.9.zip` already wraps
   its files in `tinymce/`, and `langs.zip` keeps them under `langs/`, so
   `build.sh` flattens it with `unzip -j`.

   Because these files aren't in the `.orig.tar.gz`, dpkg-source records
   them in the Debian diff. Two consequences:
   - Binary files (currently two `tinymce-mobile.woff` fonts) can't be
     expressed as a diff, so `build.sh` scans the fetched files and writes
     `debian/source/include-binaries` at build time.
   - `debian/source/options` sets `single-debian-patch`, because
     dpkg-source otherwise refuses to generate a diff for upstream-file
     changes that no quilt patch covers.

   The source package still rebuilds without network access. It's just
   less tidy than Debian's separate tarballs.
3. **Ship unminified source** in
   `debian/missing-sources/publickey-0e011cb1.js`, as Debian does, for the
   bundled minified `publickey.js` (GPL source availability).

## Database migrations

Debian applies schema upgrades with dbconfig-common, from files in
`debian/sql/{mysql,pgsql,sqlite3}/<version>`. This is separate from
upstream's own mechanism (timestamped `SQL/{mysql,postgres,sqlite}/*.sql`
files applied by `bin/updatedb.sh`). On upgrade, `dbc_go` in
`roundcube-core.postinst` runs every file whose name sorts after the
previously installed package version and no later than the new one,
according to `dpkg --compare-versions`. It never looks at the actual
database. `execute_after_dh_install` in `debian/rules` copies the whole
`debian/sql/` tree, so a new file there needs no other wiring.

Salsa's files stop at `1.6.1+dfsg-1`, which covers upstream's schema up to
timestamp `2022081200`. `debian/sql/*/1.7.4-1` adds the two later upstream
migrations, copied verbatim for all three backends:

- `2022100100.sql` adds an `uploads` table (used by 1.7's chunked upload
  handling).
- `2025092300.sql` renames `session.changed` to `session.expires_at`, with
  an index rename and a data migration.

The name `1.7.4-1` sorts after any Debian 1.6.x version and before this
package's own `1.7.x-ppa<timestamp>` versions, so upgrades from Debian's
1.6 package run it exactly once.

A missing migration file doesn't break the build or the install. It just
leaves upgraded databases on the old schema. So `recipe/build.sh`'s
`check_sql_migrations()` fails the build if any upstream
`SQL/*/<timestamp>.sql` at the pinned commit is newer than the highest
timestamp captured in `debian/sql/`. It finds that timestamp through the
`system.roundcube-version` update every migration file contains. It can't
detect upstream edits to migrations that are already captured, which is
why the release checklist diffs them.

`debian/sqlupdate` is salsa's tool for generating these files, copied
unmodified. It concatenates the upstream SQL files added since the last
commit that touched `debian/sql/`, and refuses to continue if an
already-captured file was modified. It needs `debian/sql/`'s git history
to find that commit. This repo only has a copy of salsa's files, not
their history, so `1.7.4-1` follows the same logic but was assembled by
hand. Once this repo has its own history of `debian/sql/` changes, run it
directly: `debian/sqlupdate <new-deb-version> <old-upstream-tag-or-commit>`.

Upstream rarely changes the schema in patch releases. Both migrations in
`1.7.4-1` arrived with 1.7.0 and are unchanged through 1.7.7, and the 19
releases of the 1.6 line added none.

## Binary packages

The same six as Debian: `roundcube-core`, `roundcube`, `roundcube-mysql`,
`roundcube-pgsql`, `roundcube-sqlite3` and `roundcube-plugins` (which
includes the managesieve plugin).

## Build targets

`source.yml` builds for trixie amd64 and resolute amd64. Only the trixie
build is deployed.

There's no arm64 target because every binary package is
`Architecture: all`. `update-repo.sh` lists `Architecture: all` packages in
every architecture's `Packages` index, so arm64 clients get them anyway.
An arm64 target would also need a cross-build, which fails for this
package: Debian's `debian/control` doesn't mark build tools such as
`cleancss` as `:native`, so `mk-build-deps --host-arch arm64` looks for a
nonexistent `cleancss:arm64`.

Noble is excluded because its PHP libraries are older than 1.7's
`composer.json` floors, even after the guzzle/crypt_gpg floor patch:

| Library | Needs | Noble has |
|---|---|---|
| `guzzlehttp/promises` | >=2.0 | 1.5.3 |
| `guzzlehttp/guzzle` | >=7.9.2 | 7.4.5 |
| `league/commonmark` | >=2.7 | 2.4.2 |
| `bacon/bacon-qr-code` | >=3.0.0 | 2.0.8 |

Supporting noble would mean relaxing floors far below what upstream tests
against.

## Tests

### `dh_auto_test`

Upstream's phpunit suite runs at build time with `--fail-on-skipped`.
Salsa's test patches (`adjust-test-environment-for-dep8`,
`mark-flaky-tests-as-such`, `dont-force-set-session.gc_probability=1`,
`fix-upstream-test-suite`,
`Tests-Use-mocked-Guzzle-client-in-Modcss-action-test`,
`Fix-FTBFS-with-phpunit-11`, `Fix-flaky-test`) target older test code and
don't apply to 1.7, which uses phpunit attributes, a `Roundcube\Tests`
namespace and `.ci/` for test config. They aren't carried. Instead,
because the build has no `composer install` and so no
`vendor/autoload.php`:

- `provide-tests-autoloader.patch` adds two `spl_autoload_register`
  callbacks to `tests/bootstrap.php`. One maps the `Roundcube\Tests\`
  namespace onto `tests/`. The other builds a classmap from each
  `plugins/*/composer.json`'s `autoload.classmap`.
- `mark-qrcode-test-flaky.patch` puts `QrcodeTest::test_run` in the
  `qrcode` group, so `debian/rules` can exclude it on 32-bit architectures.
  Salsa's `mark-flaky-tests-as-such.patch` treated the same test this way.
  The test passes elsewhere because `fix-autoload-locations.patch` makes
  the `BaconQrCode\*` classes loadable.
- `drop-slow-test-detector-extension.patch` removes the
  `Ergebnis\PHPUnit\SlowTestDetector\Extension` bootstrap entry from
  `tests/phpunit.xml`. The extension is a require-dev composer package
  that's never installed, and with `failOnWarning="true"` the resulting
  warning fails the build.

`fix-install-path.patch` and
`Avoid-dependency-on-new-package-mlocati-ip-lib.patch` also affect the
tests (see their entries above).

### `debian/tests/*` (autopkgtest)

Not ported. Debian ships 9 tests that run against the installed package,
covering config file ownership and permissions, the dedicated system user,
the web installer and so on: `apache2`, `check-upstream-version-number`,
`cleanup`, `config-ownership-perms`, `control`, `dbconfig-no-thanks`,
`hardening-dedicated-user`, `installer-checks`, `lighttpd`. Whether to
port them is undecided. CI therefore never installs or upgrades the
package.

## Release checklist: bumping the pinned version

1. **Update `source.yml`'s `pin:`** to the new tag's commit, and the
   version string in `recipe/get-version.sh` to match. The version can't
   be derived at build time: with `pin:`, CI never fetches a tag, and
   upstream's `RCMAIL_VERSION` constant names the branch (`1.7-git`), not
   the release.
2. **Compare salsa's `debian/patches/` directory with its `series`**, not
   just with this package's `series`: a patch can be active on salsa
   without ever having been evaluated here. For each patch whose DEP-3
   `Origin:` header suggests it's merged upstream, check the code at the
   new pin (`git show <pin>:<path>`). Don't rely on a dry run with plain
   `patch -p1 --forward`: it accepts fuzzy matches that dpkg-source's
   quilt integration (fuzz 0) rejects, so an already-merged patch can look
   like it still applies.
3. **Re-justify `lower-guzzle-crypt_gpg-floors-for-trixie.patch`** by
   checking both libraries' changelogs between the old and new pins. If
   Roundcube starts using APIs that only exist above trixie's versions,
   the package still builds and fails at runtime.
4. **Check whether the `debhelper-compat (= 13)` override in
   `debian/control` is still needed.** It's a direct edit, not a patch
   (see "`debian/control`" above), so a fresh comparison with salsa's
   patches won't flag it.
5. **Diff upstream's already-captured `SQL/{mysql,postgres,sqlite}/`
   files** (timestamps up to `2025092300`) against the new tag.
   `check_sql_migrations()` only catches new files, not upstream fixes to
   existing ones.
6. **Add a `debian/sql/{mysql,pgsql,sqlite3}/<new-version>-1` migration**
   for any upstream schema files newer than `2025092300`.
   `check_sql_migrations()` fails the build until you do, but choosing
   what goes in the file and naming it is manual.
7. **Re-check the build-time downloads** in `recipe/build.sh` against the
   new tag's `jsdeps.json`. If a version or sha1 changed, download the new
   file, check it against `jsdeps.json`'s sha1, and record its sha256 in
   `build.sh`.
8. **Re-check the noble exclusion** (see "Build targets") against noble's
   current package versions.
9. **Re-check `composer.json`'s `"php"` constraint and any new
   `symfony/polyfill-*` requirements** against the target distros' PHP
   versions. A polyfill requirement means upstream calls something newer
   than some PHP it supports. This build never installs composer
   packages, so a missing function fails at runtime with no build
   warning. `backport-php85-array-first-last.patch` is an example.
10. **Re-check `bin/update.sh`'s exit status under `DEBIAN_PKG=1`**
    against `update-script.patch`. The postinst runs it under `set -e`, so
    any new upstream failure path that the Debian mode doesn't satisfy
    breaks upgrades, and CI doesn't catch it.

## Switching to Debian's official package

When Debian packages Roundcube 1.7 and this package is retired in its
favour, check the following.

1. **dbconfig-common may rerun schema migrations.** `apt` sees the switch
   as an ordinary upgrade of `roundcube-core`, so dbconfig-common treats
   this package's version (`1.7.x-ppa<timestamp>`) as the old version.
   Debian's first 1.7 migration file will very likely include the same
   `uploads` table and `session.expires_at` rename as `1.7.4-1`, under a
   different name. Whether dbconfig-common runs it depends on how the two
   version strings compare, which can't be predicted (Debian has used
   `+dfsg` repack suffixes, for example). Neither statement can run twice:
   `CREATE TABLE` has no `IF NOT EXISTS`, and the column is already
   renamed. So a rerun fails.

   To avoid depending on version comparison:

   a. Write `/etc/dbconfig-common/roundcube-core.conf` containing
      `dbc_upgrade='false'`. dbconfig-common's `dbc_read_package_config()`
      sets `dbc_upgrade=true` and then sources this file, so the file
      wins. Preseeding the `dbconfig-upgrade` debconf question isn't
      reliable: dbconfig-common's own source says to edit the
      configuration files instead.
   b. Install Debian's package by explicit version (`apt install
      roundcube-core=<debian-version>`). No schema changes are applied
      automatically, because of (a).
   c. Run `/usr/share/roundcube/bin/updatedb.sh` (shipped by both this
      package and Debian's) against the database. It reads the schema
      version stored in the database and applies only the upstream
      migrations that are actually missing.
   d. Remove `/etc/dbconfig-common/roundcube-core.conf`. This step is
      required: the file affects every later upgrade, so leaving it would
      silently disable Debian's future schema migrations.

   If (a) is skipped and a migration does rerun, `apt upgrade` stops with
   an SQL error and leaves `roundcube-core` half-configured. Nothing is
   corrupted. To recover, remove the already-applied statements from the
   failing file under
   `/usr/share/dbconfig-common/data/roundcube/upgrade/<db>/<version>`
   (a plain data file that dpkg doesn't protect), then run
   `dpkg --configure roundcube-core`.

2. **Remove any apt pin favouring this PPA.** A `Pin-Priority` in
   `/etc/apt/preferences.d/` that prefers this PPA would keep apt choosing
   its build over Debian's. Installing Debian's version explicitly, as in
   step 1b, avoids relying on apt's preference order.

3. **Expect conffile prompts.** If files in `/etc/roundcube/` differ
   between the two packages, dpkg asks whether to keep the local version.
   Allow for that if the switch is scripted.

4. **Compare file layouts if anything looks wrong.** Both packages should
   install to the same paths (`dpkg -L roundcube-core`), including
   `openpgp.min.js` under `usr/share/roundcube/plugins/enigma/`.
