# mrb-workspace — learning multi-repo Maven builds & releases

This is a tiny Java app split across **four separate git repositories**. The point
is not the code (it prints a greeting) but **how the repos build against each other
using released versions**.

| Repo | What it is | Depends on (release version) |
|---|---|---|
| [`mrb-parent`](https://github.com/edwingoogle1/mrb-parent)     | Parent POM: Java version, plugin versions, where to publish | — |
| [`mrb-common`](https://github.com/edwingoogle1/mrb-common)     | Library: `TextUtils`                         | `mrb-parent` |
| [`mrb-greeting`](https://github.com/edwingoogle1/mrb-greeting) | Library: `GreetingService` (uses `TextUtils`) | `mrb-parent`, `mrb-common` |
| [`mrb-app`](https://github.com/edwingoogle1/mrb-app)           | Runnable app (fat jar)                       | `mrb-parent`, `mrb-greeting` (→ `mrb-common` transitively) |

```
 mrb-parent ──▶ mrb-common ──▶ mrb-greeting ──▶ mrb-app
   (POM)          (jar)           (jar)          (runnable jar)
```

This repo (`mrb-workspace`) is a *meta-repo*: it holds no Java code, just the list of
repos, scripts to clone/build them all, and this guide.

---

## 1. The core idea

In a single repo you'd use a multi-module build, and Maven builds everything from source in one go.
**Across repos, there is no shared source tree.** A repo only ever sees *other repos' published
artifacts* (jar + pom) from a Maven repository: GitHub Packages here, Nexus/Artifactory at most companies.

So the contract between repos is **groupId:artifactId:version**, for example
`com.example.mrb:mrb-common:1.0.0`.

### SNAPSHOT vs release

| | `1.1.0-SNAPSHOT` | `1.0.0` |
|---|---|---|
| Meaning | "work in progress towards 1.1.0" | a finished, frozen version |
| Can be re-published? | Yes, every build overwrites it | **No.** Immutable forever |
| Reproducible? | No, it changes under you | Yes |
| Use for | local dev of a cross-repo change | anything another repo/team depends on, and anything deployed |

Every repo here keeps `X.Y.Z-SNAPSHOT` in its committed POM, and **depends on upstream repos
only by release version**, e.g. in `mrb-greeting/pom.xml`:

```xml
<properties>
  <mrb-common.version>1.0.0</mrb-common.version>
</properties>
```

---

## 2. How a release happens (fully automated in CI)

Nobody picks version numbers or pushes tags by hand. Two tools do it:

- **[release-please](https://github.com/googleapis/release-please)** (in every component repo,
  `.github/workflows/release.yml`) decides **the next version** from commit messages.
- **[Renovate](https://docs.renovatebot.com)** (in this workspace repo,
  `.github/workflows/renovate.yml`) **bumps downstream repos** when an upstream one releases.

### Commit messages decide the version (Conventional Commits)

| Commit message | Example: last release 1.2.3 → |
|---|---|
| `fix: handle null in banner()` | **1.2.4** (patch) |
| `feat: add TextUtils.shout()` | **1.3.0** (minor) |
| `feat!: rename capitalize()` or a `BREAKING CHANGE:` footer | **2.0.0** (major) |
| `chore:`, `docs:`, `ci:`, `test:`, `refactor:` | no release |

### The flow in one repo

```
push "feat: add shout()" to main
   │
   ▼  release-please (every push to main)
PR "chore(main): release 1.1.0"      ← shows the version + CHANGELOG; keeps updating
   │                                   as more commits land
   ▼  YOU merge the release PR         (this is the only human step: *when* to release)
tag v1.1.0 + GitHub Release
   │
   ▼  publish job (same workflow)
mvn versions:set 1.1.0 → mvn deploy → GitHub Packages, jars attached to the release
```

Files release-please maintains in each repo:

- `.release-please-manifest.json`: the last released version (the source of truth)
- `CHANGELOG.md`: a new entry per release, listing its `feat:` and `fix:` commits
- `release-please-config.json`: settings (`release-type: simple`, tags are `vX.Y.Z`)

The committed `pom.xml` version stays a `-SNAPSHOT` dev label; the real version is
only set inside the CI run, exactly as before.

### Where it publishes

`mrb-parent` defines it once for everyone:

```xml
<distributionManagement>
  <repository>
    <id>github</id>
    <url>https://maven.pkg.github.com/${github.owner}/${project.artifactId}</url>
  </repository>
</distributionManagement>
```

`${project.artifactId}` is resolved in each child, so `mrb-common` publishes to the
`mrb-common` repo's package registry (that's why repo name = artifactId).

### Where it downloads from

Each child POM declares:

```xml
<repositories>
  <repository>
    <id>github</id>
    <url>https://maven.pkg.github.com/edwingoogle1/*</url>
  </repository>
</repositories>
```

Why not put this in the parent too? **Maven has to download the parent POM before it can
read anything inside it.** So the place to find the parent has to be declared in the child,
or in `settings.xml`.

---

## 3. The release train, automated

Renovate runs once a day at 21:17 UTC (or right away with `gh workflow run Renovate` in this repo). When it sees a
newer `com.example.mrb:*` release than a POM asks for, it opens a PR in that repo:

```
mrb-common: merge release PR → 1.1.0 published
   │
   ▼  Renovate
mrb-greeting: PR "fix(deps): update dependency com.example.mrb:mrb-common to v1.1.0"
   │   CI runs against the real 1.1.0 → merge it
   ▼  release-please sees a fix: commit
mrb-greeting: PR "chore(main): release 1.0.1" → merge → 1.0.1 published
   │
   ▼  Renovate
mrb-app: PR "fix(deps): update ... mrb-greeting to v1.0.1" → merge → release PR → ...
```

The bump commits are `fix(deps):` on purpose, so each downstream repo gets a patch release
and the change flows all the way to `mrb-app`. A new `mrb-parent` release produces bump PRs
for `<parent><version>` in all three children.

Order still matters, but now it falls out naturally: a downstream bump PR can only appear
after the upstream release exists.

---

## 4. Walk-through: shipping a change that spans repos

Say you want to add `TextUtils.shout()` in `mrb-common` and use it from `mrb-app`.

**a) Develop locally with SNAPSHOTs (no release yet)**

```bash
cd mrb-common   # edit code; POM version is 1.1.0-SNAPSHOT
mvn install     # puts mrb-common:1.1.0-SNAPSHOT into ~/.m2

cd ../mrb-app
mvn package -Dmrb-common.version=1.1.0-SNAPSHOT   # try it without editing the POM
```

(For `mrb-app` you'd add an explicit `mrb-common` dependency, because the app now uses it directly.)

**b) Release upstream**

```bash
cd mrb-common && git commit -am "feat: add TextUtils.shout()" && git push
```

Then merge the `chore(main): release 1.1.0` PR that appears.

**c) Downstream**

Renovate opens the bump PRs. For `mrb-app`, which now uses `shout()` directly, commit the
code change together with `<mrb-common.version>1.1.0</mrb-common.version>` as a `feat:`
commit, and merge its release PR.

Note that `mrb-greeting` didn't need code changes. Even if it still said `mrb-common 1.0.0`,
`mrb-app` asking for `1.1.0` directly wins under Maven's **"nearest wins"** rule. Check it with:

```bash
mvn dependency:tree
```

---

## 5. Building everything on your machine

### Maven settings for this workspace (no company registry)

The workspace has its own Maven configuration in `.mvn/`, which Maven finds automatically
whenever you run `mvn` anywhere under this folder (including inside `mrb-common/` etc.):

- `.mvn/maven.config` tells Maven to use `.mvn/settings.xml` **instead of** `~/.m2/settings.xml`,
  and a separate local repository, `.mvn/repository/` (git-ignored).
- `.mvn/settings.xml` has **no mirrors and no profiles**. Dependencies come straight from
  Maven Central and GitHub Packages, never through a company Nexus/Artifactory, and your
  normal `~/.m2` is untouched. Nothing is ever deployed from your machine; only GitHub
  Actions publishes releases.

GitHub Packages needs a token **even for public packages**. The settings read it from an
environment variable; `build-all.sh` sets it from the GitHub CLI automatically. For your own
`mvn` commands:

```bash
export GH_PKG_TOKEN=$(gh auth token)   # needs the read:packages scope (gh auth refresh -s read:packages)
```

### Clone and build

```bash
git clone https://github.com/edwingoogle1/mrb-workspace.git
cd mrb-workspace
./clone-all.sh                     # clones the 4 repos next to this README
./build-all.sh                     # mvn install each repo, in the order in repos.txt
java -jar mrb-app/target/mrb-app-*-all.jar edwin
```

Output:

```
+---------------+
| Hello, Edwin! |
+---------------+

Built from:
  mrb-app      1.0.0
  mrb-greeting 1.0.0
  mrb-common   1.0.0
```

The "Built from" lines come from the versions baked into each jar at build time, so you can
*see* which release of each repo ended up in the app.

### No token / offline?

```bash
./build-all.sh --release 1.0.0
```

This repeats what CI does on a `v1.0.0` tag, but locally: each repo is temporarily set to
`1.0.0`, built and `mvn install`ed into `~/.m2` in order, and then the POMs are restored.
Downstream repos then find the "releases" in `~/.m2` without contacting GitHub.

### Or just download the app

Each `mrb-app` GitHub Release has `mrb-app-X.Y.Z-all.jar` attached.

---

## 6. Things to try

- `mvn help:effective-pom` in `mrb-common`: see everything it inherits from `mrb-parent`.
- `mvn dependency:tree` in `mrb-app`: see `mrb-common` arriving transitively.
- Try to re-publish an existing version (re-run a finished Release run): GitHub Packages rejects it (409 Conflict).
  **Releases are immutable.**
- Change the JUnit version in `mrb-parent`, release parent `v1.1.0`, then bump
  `<parent><version>` in each child. That's how build-wide changes roll out.
- `mvn versions:display-dependency-updates` in `mrb-app`: lists newer releases of its
  dependencies (what Dependabot/Renovate automate).

## 7. Where real teams go next

- **BOM** (bill of materials): one POM that lists a tested-together set of versions;
  apps import it instead of pinning each library.
- **Reusable workflows**: the four `release.yml` files are identical; move them to one
  shared workflow that each repo calls with `uses:`.
- **maven-release-plugin** or **CI-friendly `${revision}`**: other ways to manage versions.
  The tag-driven `versions:set` approach used here is the simplest to follow.
