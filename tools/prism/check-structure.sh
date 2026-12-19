#!/usr/bin/env bash
#
# tools/prism/check-structure.sh — the PRISM structure check (ADR-0003).
#
# Fails when the on-disk repo layout drifts from the rules in
# src/MODULES-README.md, so docs and structure cannot silently drift, or when a
# name disagrees with tools/prism/project.toml, so a half-done rename cannot
# commit. Run by `make structure`, a stage of `make verify` (so by the pre-commit
# hook and CI).
# Ported from ForgeKit .github/scripts/check-structure.sh (commit 8ba48d5);
# ForgeKit's rule numbers are kept, its rule 3 is not ported (ADR-0003), its rule
# 7 is ported by ADR-0015, and rules 8, 9 and 10 are additions (ADR-0016, ADR-0018,
# ADR-0021).
#
# Usage: tools/prism/check-structure.sh [ROOT]   (default: the git toplevel)
# Exit:  0 = every rule holds; 1 = structure errors (every one is listed);
#        2 = ROOT cannot be entered.
# Self-test: tools/prism/structure-gate-test.sh

set -uo pipefail
shopt -s nullglob

ROOT="${1:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
if ! cd "$ROOT" 2>/dev/null; then
  echo "STRUCTURE ERROR: cannot enter '$ROOT'" >&2
  exit 2
fi

ERRORS=0
err() {
  echo "STRUCTURE ERROR: $1" >&2
  ERRORS=$((ERRORS + 1))
}

# A module is a directory directly under src/ that holds __init__.py.
# *.egg-info/ and __pycache__/ are build and cache output, not modules; files
# such as src/MODULES-README.md are not directories, so the glob skips them.
# 1a. Every other directory under src/ must be a module package (an addition
#     to the port: keeps the every-directory reach of ForgeKit's rule 1).
MODULES=()
for dir in src/*/; do
  name="${dir#src/}"
  name="${name%/}"
  case "$name" in
    *.egg-info | __pycache__) continue ;;
  esac
  if [ -f "${dir}__init__.py" ]; then
    MODULES+=("$name")
  else
    err "src/${name}/ has no __init__.py; every directory under src/ must be a module package (src/MODULES-README.md \"Module Layout\")"
  fi
done

for m in "${MODULES[@]}"; do
  readme="src/${m}/README.md"
  # 1. Every module has a README.md
  if [ ! -f "$readme" ]; then
    err "src/${m}/ is missing README.md (src/MODULES-README.md \"New-module minimum\")"
  else
    # 5. The module README's line 1 is "# <module> Module"
    first=""
    IFS= read -r first <"$readme" || true
    if [ "$first" != "# ${m} Module" ]; then
      err "${readme} line 1 should be '# ${m} Module', got '${first}'"
    fi
  fi
  # 4. Every module has a non-empty tests/<module>/ (git cannot commit an
  #    empty directory, so an empty one would pass here and fail in CI)
  if [ ! -d "tests/${m}" ]; then
    err "tests/${m}/ is missing for src/${m}/ (create it with an empty .gitkeep; src/MODULES-README.md \"Tests directory\")"
  elif [ -z "$(find "tests/${m}" -mindepth 1 -print -quit)" ]; then
    err "tests/${m}/ is empty; git cannot commit an empty directory, so add a .gitkeep"
  fi
done

# 2. The AGENTS.md "## Module index" matches the modules. Only the bullets
#    inside that section count (- `<module>` — ...): AGENTS.md has other
#    sections whose bullets also start with a backticked name.
if [ -f AGENTS.md ]; then
  if ! grep -qx '## Module index' AGENTS.md; then
    err "AGENTS.md has no '## Module index' section"
  else
    INDEX_MODULES=$(awk '
      /^## Module index$/ { in_index = 1; next }
      /^##? / { in_index = 0 }
      in_index && /^- `[^`]+`/ { sub(/^- `/, ""); sub(/`.*$/, ""); print }
    ' AGENTS.md | LC_ALL=C sort)
    SRC_MODULES=""
    if [ "${#MODULES[@]}" -gt 0 ]; then
      SRC_MODULES=$(printf '%s\n' "${MODULES[@]}" | LC_ALL=C sort)
    fi
    if [ "$SRC_MODULES" != "$INDEX_MODULES" ]; then
      err "AGENTS.md \"Module index\" does not match the modules under src/"
      echo "  src/ has:" >&2
      echo "$SRC_MODULES" | sed 's/^/    /' >&2
      echo "  AGENTS.md index has:" >&2
      echo "$INDEX_MODULES" | sed 's/^/    /' >&2
    fi
  fi
fi

# 6. Required top-level files. ForgeKit's public/README.md is a Symfony web root
#    with no Python counterpart.
for f in README.md AGENTS.md ORCHESTRATOR.md LICENSE .gitignore src/MODULES-README.md; do
  if [ ! -f "$f" ]; then
    err "Required file missing: $f"
  fi
done

# 7. Every `--repo <name>` in the agent docs names this repository's folder
#    (ADR-0015; ForgeKit's rule 7 checked CLAUDE.md's "indexed by GitNexus as
#    **X**"). A project copied from this template inherits these docs, and every
#    documented graph query would then fail on its --repo check.
REPO_DIR="$(basename "$(pwd -P)")"
for f in AGENTS.md ORCHESTRATOR.md PRISM.md; do
  [ -f "$f" ] || continue
  while IFS= read -r name; do
    if [ "$name" != "$REPO_DIR" ]; then
      err "${f} says --repo '${name}', but the repository folder is '${REPO_DIR}'; update the doc (ADR-0015)"
    fi
  done < <(grep -oE -- '--repo [A-Za-z0-9._-]+' "$f" | sed 's/^--repo //')
done
if [ -f AGENTS.md ] && ! grep -qE -- '--repo [A-Za-z0-9._-]+' AGENTS.md; then
  err "AGENTS.md names no '--repo <name>' for the code-graph queries (ADR-0015)"
fi

# 8. Every name agrees with tools/prism/project.toml, the one file a copy or a
#    new machine edits (ADR-0016; docs/DOWNSTREAM.md). An addition: ForgeKit
#    derives the ledger's name from origin but never checks that anything agrees.
#    Each clause lists its own errors, so `make structure` is a rename's worklist.
IDENTITY="tools/prism/project.toml"
ID_KEYS=(repo maintainer copyright_holder dev_host dev_checkout chrome_profile inherited_names adr_namespace adr_migrated workflow_mode)
# Keys rule 8a lets be empty: the template's ADR namespace and migration (ADR-0046).
MAY_BE_EMPTY=" adr_namespace adr_migrated "
declare -A ID=()
ID_OK=1

# The PEP 503 form of a name: lowercase, with each run of -, _ and . a single -.
pep503() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[-_.]+/-/g'; }

# 8a. The file's shape: a flat TOML subset, so this script can read it without a
#     parser. Full-line comments and `key = "value"` or `key = 'value'` only.
if [ ! -f "$IDENTITY" ]; then
  err "Required file missing: ${IDENTITY} (ADR-0016)"
  ID_OK=0
else
  line_no=0
  while IFS= read -r line || [ -n "$line" ]; do
    line_no=$((line_no + 1))
    case "$line" in
      '' | '#'*) continue ;;
    esac
    if [[ "$line" =~ ^([a-z_]+)\ =\ \"([^\"\\]*)\"$ ]] || [[ "$line" =~ ^([a-z_]+)\ =\ \'([^\']*)\'$ ]]; then
      key="${BASH_REMATCH[1]}"
      value="${BASH_REMATCH[2]}"
      known=0
      for k in "${ID_KEYS[@]}"; do
        [ "$k" = "$key" ] && known=1
      done
      if [ "$known" -eq 0 ]; then
        err "${IDENTITY} line ${line_no}: unknown key '${key}' (ADR-0016)"
        ID_OK=0
      elif [ -n "${ID[$key]+set}" ]; then
        err "${IDENTITY} line ${line_no}: sets '${key}' twice (ADR-0016)"
        ID_OK=0
      elif [ -z "$value" ] && [[ "$MAY_BE_EMPTY" != *" ${key} "* ]]; then
        err "${IDENTITY} line ${line_no}: '${key}' is empty (ADR-0016)"
        ID_OK=0
      else
        ID[$key]="$value"
      fi
    else
      err "${IDENTITY} line ${line_no} is not a comment or a key = \"value\" line (ADR-0016)"
      ID_OK=0
    fi
  done <"$IDENTITY"
  for k in "${ID_KEYS[@]}"; do
    # Older copies predate local mode and retain hosted behavior.
    [ "$k" = workflow_mode ] && [ -z "${ID[$k]+set}" ] && continue
    if [ -z "${ID[$k]+set}" ] && ! grep -qE "^${k} = " "$IDENTITY"; then
      err "${IDENTITY} is missing the key '${k}' (ADR-0016)"
      ID_OK=0
    fi
  done
  if [ -n "${ID[workflow_mode]+set}" ] && [[ "${ID[workflow_mode]}" != local && "${ID[workflow_mode]}" != hosted ]]; then
    err "${IDENTITY}: workflow_mode must be local or hosted"
    ID_OK=0
  fi
  # Rule 7's character class: these become part of commands and whole-word scans.
  for k in repo dev_host; do
    if [ -n "${ID[$k]:-}" ] && ! [[ "${ID[$k]}" =~ ^[A-Za-z0-9._-]+$ ]]; then
      err "${IDENTITY}: '${k}' must match [A-Za-z0-9._-]+, got '${ID[$k]}' (ADR-0016)"
      ID_OK=0
    fi
  done
  if [ -n "${ID[dev_checkout]:-}" ] && ! [[ "${ID[dev_checkout]}" =~ ^[A-Za-z0-9._~/-]+$ ]]; then
    err "${IDENTITY}: 'dev_checkout' must match [A-Za-z0-9._~/-]+, got '${ID[dev_checkout]}' (ADR-0016)"
    ID_OK=0
  fi
  if [ -n "${ID[inherited_names]:-}" ] && ! [[ "${ID[inherited_names]}" =~ ^[A-Za-z0-9._\ -]+$ ]]; then
    err "${IDENTITY}: 'inherited_names' must be names of [A-Za-z0-9._-]+ separated by spaces (ADR-0016)"
    ID_OK=0
  fi
fi

if [ "$ID_OK" -eq 1 ]; then
  REPO="${ID[repo]}"
  DIST="$(pep503 "$REPO")"

  # 8b. The folder (rule 7's identity, ADR-0015).
  if [ "$REPO" != "$REPO_DIR" ]; then
    err "${IDENTITY} says repo '${REPO}', but the repository folder is '${REPO_DIR}' (ADR-0016)"
  fi

  # 8c. The origin remote, which names the ledger file (ledger/README.md). The
  #     folder alone would pass a copy still pointing at its template.
  IN_GIT=0
  if [ "$(git rev-parse --show-toplevel 2>/dev/null || true)" = "$(pwd -P)" ]; then
    IN_GIT=1
    ORIGIN_URL="$(git remote get-url origin 2>/dev/null || true)"
    if [ "${ID[workflow_mode]:-hosted}" = local ]; then
      if [ -n "$ORIGIN_URL" ]; then
        err "local-only setup must not retain an origin remote; finish make init before working"
      fi
    elif [ -z "$ORIGIN_URL" ]; then
      err "this repository has no origin remote; the ledger's name comes from it (ledger/README.md, ADR-0016)"
    else
      # git's scp-like [user@]host:path, with no slash before the first colon, names
      # the repository by its path: git@host:REPO.git is REPO (ADR-0040).
      ORIGIN_PATH="$ORIGIN_URL"
      case "$ORIGIN_URL" in
        *://* | /*) ;;
        *:*) case "${ORIGIN_URL%%:*}" in */*) ;; *) ORIGIN_PATH="${ORIGIN_URL#*:}" ;; esac ;;
      esac
      ORIGIN_NAME="$(basename -s .git "$ORIGIN_PATH")"
      if [ "$ORIGIN_NAME" != "$REPO" ]; then
        err "the origin remote is '${ORIGIN_NAME}', but ${IDENTITY} says repo '${REPO}' (ADR-0016)"
      fi
    fi
  else
    err "$(pwd -P) is not the root of a git repository; the name check needs its origin and file list (ADR-0016)"
  fi

  # 8d. README.md's title. Rule 6 reports a missing file.
  if [ -f README.md ]; then
    first=""
    IFS= read -r first <README.md || true
    if [ "$first" != "# ${REPO}" ]; then
      err "README.md line 1 should be '# ${REPO}', got '${first}' (ADR-0016)"
    fi
  fi

  # 8e. pyproject.toml's [project] name, in its PEP 503 form.
  if [ ! -f pyproject.toml ]; then
    err "Required file missing: pyproject.toml (ADR-0016)"
  else
    PROJECT_NAME="$(awk '
      /^\[/ { in_project = ($0 == "[project]") }
      in_project && /^name = "/ { sub(/^name = "/, ""); sub(/".*$/, ""); print; exit }
    ' pyproject.toml)"
    if [ -z "$PROJECT_NAME" ]; then
      err "pyproject.toml has no [project] name (ADR-0016)"
    elif [ "$(pep503 "$PROJECT_NAME")" != "$DIST" ]; then
      err "pyproject.toml [project] name is '${PROJECT_NAME}'; the PEP 503 form of repo '${REPO}' is '${DIST}' (ADR-0016)"
    fi
  fi

  # 8f. uv.lock's editable root package. `audit` would catch a stale lock too,
  #     but later in the chain, and this names the cure.
  if [ ! -f uv.lock ]; then
    err "Required file missing: uv.lock (ADR-0016)"
  else
    LOCK_ROOT="$(awk '
      /^\[\[package\]\]$/ { name = "" }
      /^name = "/ { name = $0; sub(/^name = "/, "", name); sub(/"$/, "", name) }
      /^source = \{ editable = "\." \}$/ { print name; exit }
    ' uv.lock)"
    if [ -z "$LOCK_ROOT" ]; then
      err "uv.lock has no editable root package (ADR-0016)"
    elif [ "$LOCK_ROOT" != "$DIST" ]; then
      err "uv.lock's root package is '${LOCK_ROOT}', not '${DIST}'; re-lock with: uv lock (ADR-0016)"
    fi
  fi

  # 8g. The checkout ends in the repo's name. The Orchestrator runs in it (ADR-0027),
  #     so no second checkout or line number needs checking.
  last="${ID[dev_checkout]%/}"
  last="${last##*[\\/]}"
  if [ "$last" != "$REPO" ]; then
    err "${IDENTITY}: 'dev_checkout' ends in '${last}', not repo '${REPO}' (ADR-0016)"
  fi

  # 8h. An accepted ADR governs only `all` or a module that exists, so a renamed
  #     module cannot leave its ADR behind. Other statuses are not in force.
  for adr in docs/adr/[0-9]*.md docs/adr/[a-z]*-[0-9][0-9][0-9][0-9]-*.md; do
    front="$(awk '
      /^---$/ { if (++fence == 2) exit; next }
      fence == 1 && /^status:/ { sub(/^status:[ \t]*/, ""); sub(/[ \t]*#.*$/, ""); print "status " $0 }
      fence == 1 && /^governs:/ { sub(/^governs:[ \t]*/, ""); sub(/[ \t]*#.*$/, ""); gsub(/[][ \t]/, ""); print "governs " $0 }
    ' "$adr")"
    [ "$(sed -n 's/^status //p' <<<"$front")" = accepted ] || continue
    IFS=',' read -r -a governed <<<"$(sed -n 's/^governs //p' <<<"$front")"
    for g in "${governed[@]}"; do
      found=0
      [ "$g" = all ] && found=1
      for m in "${MODULES[@]}"; do
        [ "$m" = "$g" ] && found=1
      done
      if [ "$found" -eq 0 ]; then
        err "${adr} is accepted but governs '${g}', which is not a module; supersede it (ADR-0016)"
      fi
    done
  done

  # 8i. The ledger file (ledger/README.md, the origin-basename rule).
  if [ ! -f "ledger/${REPO}.md" ]; then
    err "ledger/${REPO}.md is missing; give it a one-line title (ledger/README.md, ADR-0016)"
  fi

  # 8j. Every project.toml placeholder in the docs is a real key, so a typo cannot
  #     reach a prompt. Other <...> text in these docs is not a key.
  for f in ORCHESTRATOR.md PRISM.md docs/DOWNSTREAM.md INSTALL.md; do
    [ -f "$f" ] || continue
    while IFS= read -r token; do
      k="${token#<}"
      k="${k%>}"
      if [ -z "${ID[$k]+set}" ]; then
        err "${f} uses the placeholder '${token}', which is not a key in ${IDENTITY} (ADR-0016)"
      fi
    done < <(grep -oE '<(repo|maintainer|copyright_[a-z_]+|chrome_[a-z_]+|dev_[a-z_]+|orchestrator_[a-z_]+)>' "$f" | LC_ALL=C sort -u)
  done

  # 8k. The license (ADR-0018). pyproject.toml's `license` names it, LICENSE holds
  #     it, and copyright_holder has a notice line. For MIT, LICENSE apart from its
  #     notice lines is the SPDX text, byte for byte: GitHub's detection reports MIT
  #     for a reworded copy, so it cannot be the check. Rule 6 reports a missing file.
  MIT_TEXT_SHA256="25c4576db4a90ddaddaf1b5cd83dc1a537e600041009f6ca71ec62d770ea4390"
  PROJECT_LICENSE=""
  if [ -f pyproject.toml ]; then
    PROJECT_LICENSE="$(awk '
      /^\[/ { in_project = ($0 == "[project]") }
      in_project && /^license = "/ { sub(/^license = "/, ""); sub(/".*$/, ""); print; exit }
    ' pyproject.toml)"
    if [ -z "$PROJECT_LICENSE" ]; then
      err "pyproject.toml has no [project] license = \"<SPDX expression>\" (ADR-0018)"
    fi
  fi
  if [ -f LICENSE ]; then
    if ! grep -qxF -- "${ID[copyright_holder]}" < <(sed -nE 's/^Copyright \(c\) [0-9]{4}(-[0-9]{4})? //p' LICENSE); then
      err "LICENSE has no line 'Copyright (c) <year> ${ID[copyright_holder]}' (ADR-0018, docs/DOWNSTREAM.md)"
    fi
    # The notice block is the run of notice lines from line 3; only it is removed.
    TEXT_SHA="$(LC_ALL=C awk '
      NR >= 3 && !done && /^Copyright \(c\) [0-9]{4}(-[0-9]{4})? [^ ]/ { next }
      NR >= 3 { done = 1 }
      { print }
    ' LICENSE | sha256sum)"
    TEXT_SHA="${TEXT_SHA%% *}"
    if [ "$PROJECT_LICENSE" = MIT ]; then
      if [ "$TEXT_SHA" != "$MIT_TEXT_SHA256" ] || [ -n "$(tail -c 1 LICENSE)" ]; then
        err "LICENSE is not the SPDX MIT text apart from its notice lines, but pyproject.toml says license = \"MIT\" (ADR-0018)"
      fi
    elif [ "$TEXT_SHA" = "$MIT_TEXT_SHA256" ]; then
      err "LICENSE is the MIT text, but pyproject.toml says license = \"${PROJECT_LICENSE}\" (ADR-0018)"
    fi
  fi

  # 8l. README.md states the license, and credits the maintainer on exactly one
  #     exact line, which is rule 9's only allowance for a person's name.
  if [ -f README.md ]; then
    LICENSE_LINE="License: ${PROJECT_LICENSE}. See [\`LICENSE\`](LICENSE)."
    if [ -n "$PROJECT_LICENSE" ] && ! grep -qxF -- "$LICENSE_LINE" README.md; then
      err "README.md has no line '${LICENSE_LINE}' (ADR-0018)"
    fi
    CREDIT_LINE="Created by ${ID[maintainer]}."
    credits="$(grep -cxF -- "$CREDIT_LINE" README.md)"
    if [ "$credits" != 1 ]; then
      err "README.md should have the line '${CREDIT_LINE}' exactly once, found ${credits} (ADR-0018)"
    fi
  fi

  # 8m. The ADR namespace (ADR-0046). A copy, whose repo is not one of inherited_names,
  #     names its own ADRs <adr_namespace>-NNNN, where the template's bare NNNN can never
  #     reach; the template's adr_namespace and adr_migrated are empty. Every namespaced
  #     ADR is in adr_namespace, and rule H1 keeps an ADR file forever, so once one exists
  #     the key can never change.
  NS="${ID[adr_namespace]}"
  NS_RE='^[a-z][a-z0-9]{1,15}$'
  IS_COPY=1
  read -r -a NS_INHERITED <<<"${ID[inherited_names]}"
  for name in "${NS_INHERITED[@]}"; do
    [ "$name" = "$REPO" ] && IS_COPY=0
  done
  if [ -n "$NS" ] && ! LC_ALL=C grep -qxE '[a-z][a-z0-9]{1,15}' <<<"$NS"; then
    err "${IDENTITY}: 'adr_namespace' must match ${NS_RE}, got '${NS}' (ADR-0046)"
  elif [ "$IS_COPY" -eq 0 ] && [ -n "$NS" ]; then
    err "${IDENTITY}: repo '${REPO}' is one of inherited_names, so this is the template, whose adr_namespace is empty; a copy sets it (ADR-0046)"
  elif [ "$IS_COPY" -eq 1 ] && [ -z "$NS" ]; then
    err "${IDENTITY}: this copy has no 'adr_namespace': set it once, as make init does, from a letter, [a-z0-9]{2,16} (ADR-0046, docs/DOWNSTREAM.md)"
  fi
  MIGRATED="${ID[adr_migrated]}"
  if [ "$IS_COPY" -eq 0 ] && [ -n "$MIGRATED" ]; then
    err "${IDENTITY}: the template's 'adr_migrated' is empty; only a copy migrates its own ADRs (ADR-0046)"
  elif [ -n "$MIGRATED" ] && ! LC_ALL=C grep -qxE "[0-9]{4}:${NS:-x}-[0-9]{4}( [0-9]{4}:${NS:-x}-[0-9]{4})*" <<<"$MIGRATED"; then
    err "${IDENTITY}: 'adr_migrated' must be NNNN:${NS:-<adr_namespace>}-NNNN pairs, one space apart, got '${MIGRATED}' (ADR-0046)"
  else
    # Each pair names the file it moved to, which rule H1 keeps forever.
    for pair in $MIGRATED; do
      moved=(docs/adr/"${pair#*:}"-*.md)
      if [ "${#moved[@]}" -ne 1 ]; then
        err "${IDENTITY}: adr_migrated moved an ADR to ${pair#*:}, but docs/adr/ has ${#moved[@]} files for it, not one (ADR-0046)"
      fi
    done
  fi
  for adr in docs/adr/[a-z]*-[0-9][0-9][0-9][0-9]-*.md; do
    prefix="${adr#docs/adr/}"
    prefix="${prefix%%-*}"
    if [ "$prefix" != "$NS" ]; then
      err "${adr} is in the namespace '${prefix}', but ${IDENTITY} says adr_namespace '${NS}': adr_namespace never changes once an ADR in it exists (ADR-0046)"
    fi
  done

  # 9. No project name, host or person outside history, except where rule 7 or 8
  #    verifies it (ADR-0016), so a stale or reintroduced name blocks the commit.
  #    The names: every current value, plus each inherited name that is no longer
  #    true here (not a current value, not a module under src/). Whole words,
  #    fixed strings, any case; a name of 3 characters or fewer matches its exact
  #    case only, since most short words are something else (Python's `io`).
  #    The maintainer's full name is one such name, a phrase. Each word of it also
  #    matches alone, in its exact case as written, unless the scanned files use
  #    that word in lowercase as a whole word: then it is the project's vocabulary,
  #    not a name, and only the phrase finds it (ADR-0040 amends ADR-0016 section 4).
  if [ "$IN_GIT" -eq 1 ]; then
    lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
    read -r -a INHERITED <<<"${ID[inherited_names]}"
    read -r -a MAINTAINER_WORDS <<<"${ID[maintainer]}"
    NAMES=("$REPO" "$DIST" "${ID[dev_host]}" "${ID[dev_checkout]}"
      "${ID[chrome_profile]}" "${ID[copyright_holder]}" "${ID[maintainer]}")
    SAMPLE_MODULES=()
    for name in "${INHERITED[@]}"; do
      l="$(lower "$name")"
      current=0
      for v in "$REPO" "$DIST" "${ID[dev_host]}"; do
        [ "$(lower "$v")" = "$l" ] && current=1
      done
      for m in "${MODULES[@]}"; do
        if [ "$(lower "$m")" = "$l" ]; then
          current=1
          [ "$m" = "$name" ] && SAMPLE_MODULES+=("$m")
        fi
      done
      [ "$current" -eq 0 ] && NAMES+=("$name")
    done

    # A name that is also a module cannot be told from the module (a project named
    # for its package), so it is not scanned; rules 2, 4, 5 and 7 still bind it.
    is_module_name() {
      local m
      for m in "${MODULES[@]}"; do
        [ "$(lower "$m")" = "$(lower "$1")" ] && return 0
      done
      return 1
    }
    ANY_CASE=()
    EXACT_CASE=()
    for name in "${NAMES[@]}"; do
      is_module_name "$name" && continue
      if [ "${#name}" -le 3 ]; then
        EXACT_CASE+=(-e "$name")
      else
        ANY_CASE+=(-e "$name")
      fi
    done

    # History and the sample package's own files are not scanned: ADR files, the
    # ledger's own files, the ROADMAP, this rule's source of truth, LICENSE (rule 8k
    # checks it), and src/ and tests/ of a module named in inherited_names.
    SCAN=()
    while IFS= read -r -d '' f; do
      case "$f" in
        ledger/README.md) ;;
        docs/adr/[0-9]* | docs/adr/[a-z]*-[0-9][0-9][0-9][0-9]-* | ledger/* | docs/ROADMAP.md | LICENSE | "$IDENTITY") continue ;;
      esac
      skip=0
      for m in "${SAMPLE_MODULES[@]}"; do
        case "$f" in
          "src/${m}/"* | "tests/${m}/"*) skip=1 ;;
        esac
      done
      [ "$skip" -eq 0 ] && [ -f "$f" ] && SCAN+=("$f")
    done < <(git ls-files -co --exclude-standard -z)

    # Each word of the maintainer's name, alone. A word of 3 characters or fewer
    # keeps the short-name rule, its exact case. A longer word matches its exact
    # case, unless a scanned file has it in lowercase as a whole word: a name made
    # of common words must not turn every "test" in the prose into a hit.
    for word in "${MAINTAINER_WORDS[@]}"; do
      [ "$word" = "${ID[maintainer]}" ] && continue
      is_module_name "$word" && continue
      if [ "${#word}" -gt 3 ] && [ "${#SCAN[@]}" -gt 0 ]; then
        LC_ALL=C grep -I -q -w -F -e "$(lower "$word")" -- "${SCAN[@]}"
        rc=$?
        [ "$rc" -gt 1 ] && err "the name scan could not read every file (grep exit ${rc}) (ADR-0016)"
        [ "$rc" -eq 0 ] && continue
      fi
      EXACT_CASE+=(-e "$word")
    done

    # The allowed positions, for current names only: rule 7 or 8 verifies each.
    # Prints the line with whatever is allowed in it removed.
    public_bootstrap='git clone https://github.com/justinbodnar/Gup''Py-PRISM.git my-''project'
    public_bootstrap_cd='cd my-''project'
    allowed_removed() {
      local f="$1" n="$2" t="$3"
      case "$f" in
        README.md)
          if [ "$n" = 1 ] && [ "$t" = "# ${REPO}" ]; then
            t=""
          elif [ "$t" = "![${REPO}](docs/${DIST}-logo.png)" ] && [ -f "docs/${DIST}-logo.png" ]; then
            t=""
          elif [ "$t" = "Created by ${ID[maintainer]}." ]; then
            t=""
          elif [ "$t" = "$public_bootstrap" ]; then
            # Only the exact public template bootstrap command, also in copies.
            # Adjacent literals keep this rule's own source out of the name scan.
            t=""
          elif [ "$t" = "$public_bootstrap_cd" ] && [ "$n" -gt 1 ] \
            && [ "$(sed -n "$((n - 1))p" "$f")" = "$public_bootstrap" ]; then
            # Its exact next command is part of the same public README example.
            t=""
          fi
          ;;
        pyproject.toml)
          case "$t" in
            "name = \"${PROJECT_NAME:-}\"") t="" ;;
            'description = '*) t="${t//"$REPO"/}" ;;
          esac
          ;;
        uv.lock)
          [ "$t" = "name = \"${DIST}\"" ] && t=""
          ;;
        docs/adr/README.md)
          # An Index row is the ADR's own title: history.
          [[ "$t" =~ ^\|\ \[([a-z][a-z0-9]*-)?[0-9]{4}\]\( ]] && t=""
          ;;
        AGENTS.md | ORCHESTRATOR.md | PRISM.md)
          t="${t//"--repo ${REPO}"/}"
          ;;
      esac
      # A copy's own ADR id, <adr_namespace>-NNNN, anywhere: rule 8m verifies it.
      [ -n "$NS" ] && t="${t//"$NS"-[0-9][0-9][0-9][0-9]/}"
      printf '%s' "$t"
    }

    if [ "${#SCAN[@]}" -gt 0 ]; then
      HITS=""
      if [ "${#ANY_CASE[@]}" -gt 0 ]; then
        out="$(LC_ALL=C grep -I -H -n -i -w -F "${ANY_CASE[@]}" -- "${SCAN[@]}")"
        rc=$?
        [ "$rc" -gt 1 ] && err "the name scan could not read every file (grep exit ${rc}) (ADR-0016)"
        HITS+="${out}"$'\n'
      fi
      if [ "${#EXACT_CASE[@]}" -gt 0 ]; then
        out="$(LC_ALL=C grep -I -H -n -w -F "${EXACT_CASE[@]}" -- "${SCAN[@]}")"
        rc=$?
        [ "$rc" -gt 1 ] && err "the name scan could not read every file (grep exit ${rc}) (ADR-0016)"
        HITS+="${out}"$'\n'
      fi
      while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        f="${hit%%:*}"
        rest="${hit#*:}"
        n="${rest%%:*}"
        text="${rest#*:}"
        left="$(allowed_removed "$f" "$n" "$text")"
        found=""
        if [ "${#ANY_CASE[@]}" -gt 0 ]; then
          found="$(LC_ALL=C grep -o -i -w -F "${ANY_CASE[@]}" <<<"$left" | head -1 || true)"
        fi
        if [ -z "$found" ] && [ "${#EXACT_CASE[@]}" -gt 0 ]; then
          found="$(LC_ALL=C grep -o -w -F "${EXACT_CASE[@]}" <<<"$left" | head -1 || true)"
        fi
        if [ -n "$found" ]; then
          err "${f}:${n} names '${found}'; use a role word or a key from ${IDENTITY} (rule 9, ADR-0016, docs/DOWNSTREAM.md)"
        fi
      done < <(printf '%s' "$HITS" | LC_ALL=C sort -u)
    fi
  fi
fi

# 10. Auto-loaded instruction files stay small, and what moved out of AGENTS.md
#     stays reachable (ADR-0021). An addition: ForgeKit has no budget. Outside the
#     identity block, so a broken project.toml cannot hide it.
# 10a. The total size, in bytes: lines would pass a file of very long lines, and a
#      token count differs per vendor and needs a tokenizer. A gitignored local
#      file counts on purpose, because an agent loads it all the same. On-demand
#      docs do not count. .prism/ holds captured agent output (ADR-0023 finding 8),
#      which nothing auto-loads.
AUTOLOAD_BUDGET=16384
AUTOLOAD=()
mapfile -d '' -t AUTOLOAD < <(find . \( -name .git -o -name .venv -o -name node_modules -o -name .codegraph -o -name __pycache__ -o -name .prism \) -prune -o \
  \( -type f -o -type l \) \( -name AGENTS.md -o -name AGENTS.override.md -o -name CLAUDE.md -o -name CLAUDE.local.md \
  -o -name GEMINI.md -o -name .cursorrules -o -path '*/.claude/rules/*' -o -path '*/.cursor/rules/*' \
  -o -path '*/.github/copilot-instructions.md' \) -print0 2>/dev/null)
if ! wait "$!"; then
  err "the search for auto-loaded instruction files could not read every directory (ADR-0021)"
fi
AUTOLOAD_TOTAL=0
AUTOLOAD_SIZES=""
for f in "${AUTOLOAD[@]}"; do
  f="${f#./}"
  if ! size="$(wc -c 2>/dev/null <"$f")"; then
    err "${f} is an auto-loaded instruction file that cannot be read (ADR-0021)"
    continue
  fi
  size=$((size))
  AUTOLOAD_TOTAL=$((AUTOLOAD_TOTAL + size))
  AUTOLOAD_SIZES+=$'\n'"  ${f} = ${size}"
  # 10b. No import token: an agent may expand one, which would load a moved doc on
  #      every turn and defeat the budget. Only the location is printed.
  hit="$(LC_ALL=C grep -nE -m1 '(^|[[:space:]])@[A-Za-z0-9_./~-]' "$f" 2>/dev/null)"
  if [ -n "$hit" ]; then
    err "${f}:${hit%%:*} starts a word with an at-sign, which an agent may expand as an import; name the file as a plain path (ADR-0021)"
  fi
done
if [ "$AUTOLOAD_TOTAL" -gt "$AUTOLOAD_BUDGET" ]; then
  err "auto-loaded instruction files total ${AUTOLOAD_TOTAL} bytes, over the ${AUTOLOAD_BUDGET}-byte budget; move reference material to an on-demand doc and leave a pointer (ADR-0021):$(LC_ALL=C sort <<<"$AUTOLOAD_SIZES")"
fi

if [ -f AGENTS.md ]; then
  # 10c. Each moved section keeps its pointer, in the section an agent would look
  #      in, and the doc keeps the heading it points to. section|doc|heading.
  POINTERS=(
    'Before committing|docs/GATES.md|Gate catalogue'
    'Before committing|docs/GATES.md|Running the gate as written'
    'After the commit: `make deploy`|docs/GATES.md|Deploy declaration'
    'Context discipline (mandatory)|docs/AGENT-REFERENCE.md|Session economics'
    'Refreshing the code-graph index|docs/AGENT-REFERENCE.md|Code-graph refresh notes'
    'Session economics|docs/AGENT-REFERENCE.md|Session economics'
    'Tool-permission preamble|docs/AGENT-REFERENCE.md|Pre-approved operations'
    'Module README discipline|docs/AGENT-REFERENCE.md|Module README discipline'
    'Starter prompt template|docs/AGENT-REFERENCE.md|Starter prompt template'
  )
  for entry in "${POINTERS[@]}"; do
    IFS='|' read -r p_section p_doc p_heading <<<"$entry"
    p_text="\`${p_doc}\` § \"${p_heading}\""
    if ! grep -qxF -- "## ${p_section}" AGENTS.md; then
      err "AGENTS.md has no '## ${p_section}' section, which must hold the pointer ${p_text} (ADR-0021)"
    elif ! grep -qF -- "$p_text" < <(awk -v h="## ${p_section}" '$0 == h { in_section = 1; next } /^## / { in_section = 0 } in_section' AGENTS.md); then
      err "AGENTS.md \"${p_section}\" has no pointer ${p_text}; a moved rule must stay reachable (ADR-0021)"
    fi
    if [ -f "$p_doc" ] && ! grep -qxF -- "## ${p_heading}" "$p_doc"; then
      err "${p_doc} has no '## ${p_heading}' section, which AGENTS.md points to; a moved rule must keep its home (ADR-0021)"
    fi
  done

  # 10d. Every docs/ path AGENTS.md names exists. A glob is not a path. docs/ROADMAP.md
  #      is optional: request.md is the scope source where no item applies (ADR-0027).
  while IFS= read -r p_path; do
    [ "$p_path" = docs/ROADMAP.md ] && continue
    if [ ! -f "$p_path" ]; then
      err "AGENTS.md names ${p_path}, which does not exist (ADR-0021)"
    fi
  done < <(grep -oE 'docs/[A-Za-z0-9._/-]+\.md' AGENTS.md | LC_ALL=C sort -u)
fi

if [ "$ERRORS" -gt 0 ]; then
  echo "" >&2
  echo "Total structure errors: ${ERRORS}" >&2
  exit 1
fi

echo "structure: OK - all structure checks passed (${#MODULES[@]} module(s))"
