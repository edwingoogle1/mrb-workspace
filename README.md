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

## 2. How a release happens (tag-driven, in CI)

Every component repo has two GitHub Actions workflows:

- **`ci.yml`**: on every push/PR: `mvn verify` (compile + tests), downloading upstream
  *releases* from GitHub Packages.
- **`release.yml`**: on pushing a tag `vX.Y.Z`:
  1. `mvn versions:set -DnewVersion=X.Y.Z` (only inside the CI run; the commit keeps the SNAPSHOT)
  2. `mvn deploy`: builds, tests, and uploads the jar + pom to GitHub Packages
  3. creates a GitHub Release with the jars attached

So **the git tag is the single source of truth for the release version**, and the released
artifact can always be traced back to exactly one commit.

To release a repo:

```bash
cd mrb-common
git tag v1.1.0
git push origin v1.1.0     # → Actions → "Release" workflow → package mrb-common:1.1.0
```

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

## 3. The release order (the "release train")

Because each repo consumes *releases* of the ones before it, releasing for the first time
must go upstream → downstream:

1. tag `mrb-parent` `v1.0.0` → wait for the Release workflow ✅
2. tag `mrb-common` `v1.0.0` → its build downloads `mrb-parent:1.0.0` ✅
3. tag `mrb-greeting` `v1.0.0` → downloads `mrb-parent:1.0.0`, `mrb-common:1.0.0` ✅
4. tag `mrb-app` `v1.0.0` → downloads `mrb-greeting:1.0.0`, and Maven pulls `mrb-common:1.0.0`
   **transitively** from `mrb-greeting`'s published POM ✅

If you tag `mrb-greeting` before `mrb-common:1.0.0` exists, its build fails with
*"Could not find artifact com.example.mrb:mrb-common:jar:1.0.0"*. That's the dependency
chain doing its job.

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

**b) Release upstream first**

```bash
cd mrb-common && git commit -am "Add shout()" && git push
git tag v1.1.0 && git push origin v1.1.0
```

**c) Bump the downstream to the new release**

```bash
cd mrb-app
# in pom.xml: <mrb-common.version>1.1.0</mrb-common.version>
git commit -am "Use mrb-common 1.1.0" && git push    # CI verifies against the real release
git tag v1.1.0 && git push origin v1.1.0
```

Note that `mrb-greeting` didn't need to change at all. It still says `mrb-common 1.0.0`, but
`mrb-app` now asks for `1.1.0` directly, and Maven's **"nearest wins"** rule picks
`1.1.0`. Check it with:

```bash
mvn dependency:tree
```

---

## 5. Building everything on your machine

### One-time: give Maven a token for GitHub Packages

GitHub Packages requires authentication **even for public packages**. Create a
*classic* personal access token with the `read:packages` scope, then add to `~/.m2/settings.xml`:

```xml
<settings>
  <servers>
    <server>
      <id>github</id>   <!-- must match <repository><id> in the POMs -->
      <username>YOUR_GITHUB_USERNAME</username>
      <password>ghp_xxx_your_token</password>
    </server>
  </servers>
</settings>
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
- Try to re-run a release for an existing tag: GitHub Packages rejects it (409 Conflict).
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
- **Renovate/Dependabot**: automatically open PRs downstream when a new upstream release appears.
- **maven-release-plugin** or **CI-friendly `${revision}`**: other ways to manage versions.
  The tag-driven `versions:set` approach used here is the simplest to follow.
